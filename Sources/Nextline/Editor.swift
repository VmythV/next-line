import SwiftUI
import Markdown

@MainActor
@Observable final class Editor {
    private(set) var entry: Entry
    var preview = false
    var linkingGit = false
    enum Origin { case search, review(UUID) }
    var origin: Origin?
    var saveError: String?
    var savedRevision: Int
    private var writeStarted = false
    var dirty: Bool {
        savedRevision < entry.revision && (writeStarted || savedRevision > 0 || !entry.state.isDraft || entry.hasContent)
    }
    var isIdea: Bool { entry.state.isIdea }
    var isNewTask: Bool { entry.state == .taskDraft }
    @ObservationIgnored weak var space: Space?
    let previousFocus: SavedFocus?
    @ObservationIgnored private var delay: Task<Void, Never>?
    @ObservationIgnored private var deadline: Task<Void, Never>?

    init(_ entry: Entry, space: Space) {
        self.entry = entry
        savedRevision = entry.revision
        self.space = space
        previousFocus = SavedFocus(space.deck.window)
    }

    func binding<Value: Equatable>(_ key: WritableKeyPath<Entry, Value>) -> Binding<Value> {
        Binding(get: { self.entry[keyPath: key] }, set: {
            guard self.entry[keyPath: key] != $0 else { return }
            self.entry[keyPath: key] = $0
            self.changed()
        })
    }

    func organize(priority: Entry.Priority, tags: [String], today: Bool) {
        let previous = entry
        entry.organize(priority: priority, tags: tags, today: today)
        if entry != previous { changed() }
    }

    private func changed() {
        entry.revision += 1
        entry.updated = .now
        saveError = nil
        delay?.cancel()
        delay = schedule(deadlineReached: false)
        if deadline == nil { deadline = schedule(deadlineReached: true) }
    }

    private func schedule(deadlineReached: Bool) -> Task<Void, Never> {
        let due = ContinuousClock.now + .milliseconds(deadlineReached ? 750 : 250)
        return Task { [weak self] in
            do { try await Task.sleep(until: due) } catch { return }
            guard let self, let space else { return }
            // Cancel the other timer only. GRDB propagates cancellation to the write.
            if deadlineReached { self.delay?.cancel() } else { self.deadline?.cancel() }
            self.deadline = nil
            self.delay = nil
            guard self.dirty else { return }
            let snapshot = self.entry
            if !snapshot.state.isDraft && !snapshot.state.isIdea && snapshot.title.trimmed.isEmpty {
                self.saveError = "任务标题不能为空"; return
            }
            do {
                self.writeStarted = true
                try await space.store.autosave(snapshot)
                self.saved(snapshot)
            } catch {
                if snapshot.revision == self.entry.revision && self.dirty {
                    self.saveError = "保存失败 · \(error.localizedDescription)"
                }
            }
        }
    }

    private func saved(_ snapshot: Entry) {
        guard snapshot.revision >= savedRevision else { return }
        savedRevision = snapshot.revision
        space?.accept(snapshot)
        if !dirty { saveError = nil }
    }

    @discardableResult
    func flush(completing: Bool = false) -> Bool {
        guard let space else { return false }
        delay?.cancel()
        deadline?.cancel()
        deadline = nil
        var snapshot = entry
        if completing && isIdea && !snapshot.hasContent {
            saveError = "请写下标题或正文"; return false
        }
        if !isIdea && (!isNewTask || completing) && snapshot.title.trimmed.isEmpty {
            saveError = "任务标题不能为空"; return false
        }
        if completing && snapshot.state == .draft {
            snapshot.state = .idea
            snapshot.title = snapshot.displayTitle
            snapshot.revision += 1
        } else if completing && isNewTask {
            snapshot.state = .todo
            snapshot.rank = space.nextRank
            snapshot.revision += 1
        } else if !dirty { return true }
        do {
            try space.store.save([snapshot])
            entry = snapshot
            saved(snapshot)
            return true
        } catch {
            saveError = "保存失败 · \(error.localizedDescription)"
            return false
        }
    }
}

extension Space {
    var nextRank: Int { (entries.map(\.rank).max() ?? -1) + 1 }

    func accept(_ entry: Entry) {
        guard entry.projectID == id else { return }
        if let i = entries.firstIndex(where: { $0.id == entry.id }) {
            if entries[i].revision <= entry.revision { entries[i] = entry }
        } else { entries.append(entry) }
    }

    func begin(_ state: Entry.State, from overview: OverviewQuery? = nil) {
        guard closeEditor(refocus: false), saveReview(close: true) else { return }
        switchPage(state.isIdea ? .ideas : .tasks)
        var entry = Entry(project: id, state: state == .todo ? .taskDraft : state)
        if state == .todo && overview?.mode == .today { entry.plannedDay = .now }
        editor = Editor(entry, space: self)
        overviewOrigin = overview
    }

    func edit(_ entry: Entry, from origin: Editor.Origin? = nil) {
        guard entry.projectID == id, closeEditor(refocus: false), saveReview(close: true),
              let saved = entries.first(where: { $0.id == entry.id }),
              saved.state != .group, saved.state != .replaced else { return }
        let editor = Editor(saved, space: self)
        editor.origin = origin
        self.editor = editor
        if case .review = origin { return }
        if saved.state.isIdea != (page == .ideas) { switchPage(saved.state.isIdea ? .ideas : .tasks) }
        notebook.selected = saved.id
    }

    @discardableResult
    func closeEditor(complete: Bool = false, refocus: Bool = true) -> Bool {
        guard let editor else { return true }
        let creating = complete && editor.entry.state.isDraft && overviewOrigin == nil
        guard editor.flush(completing: complete) else { return false }
        expanded = false
        self.editor = nil
        if case .review(let id) = editor.origin {
            if refocus { reviewing = batches.first { $0.id == id && $0.result == nil } }
            return true
        }
        if creating {
            revealNew(editor.entry, title: editor.isIdea ? "已记录灵感" : "已添加任务")
        } else if editor.entry.hasContent { notebook.selected = editor.entry.id }
        if !refocus { overviewOrigin = nil }
        else if !resumeOverview() {
            if case .search = editor.origin, notebookResult == nil { workspace?.showInspector() }
            else if editor.previousFocus?.restore(in: deck.window) != true { focusTerminal() }
        }
        return true
    }

    func toggleCanvas() {
        guard let editor, editor.isIdea else { return }
        if expanded { editor.flush() }
        expanded.toggle()
    }

    @discardableResult
    func modify(_ entry: Entry, _ mutation: (inout Entry) -> Void) -> Bool {
        guard entry.projectID == id, entries.contains(where: { $0.id == entry.id && $0.revision == entry.revision }) else {
            message = "条目已变化，请重新打开。"
            return false
        }
        var changed = entry
        mutation(&changed)
        changed.revision += 1
        changed.updated = .now
        do {
            try store.save([changed])
            accept(changed)
            return true
        } catch { message = error.localizedDescription; return false }
    }

    func move(_ entry: Entry, to state: Entry.State, keepToday: Bool = false) {
        guard !entry.archived, entry.projectID == id,
              (entry.state == .todo && (state == .doing || state == .done)) ||
              (entry.state == .doing && (state == .todo || state == .done)) ||
              (entry.state == .done && state == .todo) else { return }
        let pending = entry.acceptance.filter { !$0.checked }
        if state == .done && !pending.isEmpty {
            guard confirm("还有 \(pending.count) 条验收条件未检查", pending.map(\.text).joined(separator: "\n"), action: "仍然完成") else { return }
        }
        modify(entry) { task in
            task.move(to: state)
            if state == .todo {
                task.rank = nextRank
                if keepToday && !task.planned(by: .now) { task.plannedDay = .now }
            }
        }
    }

    func convertToTask(_ entry: Entry) {
        guard entry.projectID == id, !entry.archived, entry.hasContent,
              entry.state == .idea || (entry.state == .draft && editor?.entry == entry) else { return }
        guard !batches.contains(where: { $0.snapshot.id == entry.id && $0.result == nil }) else {
            message = "请先处理待确认的拆解结果。"; return
        }
        if let editor {
            guard editor.entry == entry, editor.flush() else { return }
        }
        guard entries.contains(entry) else { return }
        var task = Entry(project: id, state: .todo, title: entry.displayTitle, body: entry.body)
        task.tags = entry.tags
        task.source = entry.id
        task.rank = nextRank
        task.created = entry.created
        var original = entry
        if original.state == .draft { original.title = entry.displayTitle }
        original.state = .decomposed
        original.updated = .now
        original.revision += 1
        do {
            try store.save([original, task])
            closeEditor(refocus: false)
            accept(original)
            accept(task)
            switchPage(.tasks)
            revealNew(task, title: "已转为任务")
        } catch { message = error.localizedDescription }
    }

    func copyPrompt(_ entry: Entry, to board: NSPasteboard = .general) {
        guard entry.projectID == id else { return }
        if let editor, editor.entry.id == entry.id, !editor.flush() { return }
        guard let entry = entries.first(where: { $0.id == entry.id }), entry.canSplit else {
            message = "请先保存并恢复到可拆解状态。"
            return
        }
        let prompt = PromptTemplate.render(project.promptTemplate ?? PromptTemplate.standard, project: project, entry: entry)
        board.clearContents()
        if board.setString(prompt, forType: .string) {
            message = "已复制拆解提示词"
        } else {
            let alert = NSAlert()
            alert.messageText = "写入剪贴板失败，请手动复制"
            let scroll = NSTextView.scrollableTextView()
            scroll.frame = NSRect(x: 0, y: 0, width: 460, height: 280)
            if let text = scroll.documentView as? NSTextView {
                text.string = prompt
                text.isEditable = false
                text.isSelectable = true
                text.selectAll(nil)
            }
            alert.accessoryView = scroll
            alert.runModal()
        }
    }

    func openImport(_ source: Entry) {
        guard source.projectID == id, let source = entries.first(where: { $0.id == source.id }), source.canSplit else {
            message = "请先恢复或重新打开来源条目。"
            return
        }
        if let other = importing?.source, other.id != source.id, !importText.trimmed.isEmpty {
            message = "请先处理「\(other.displayTitle)」中已粘贴的清单。"
            return
        }
        let input = (editor?.entry ?? source, editor, expanded, overviewOrigin)
        if let editor {
            guard editor.entry.id == source.id, closeEditor(refocus: false) else { return }
        }
        if let pending = batches.first(where: { $0.snapshot.id == source.id && $0.result == nil }) {
            importing = nil
            reviewing = pending
        } else { importing = input }
    }

    @discardableResult
    func saveReview(close: Bool = false) -> Bool {
        guard let reviewing else { return true }
        do {
            if batches.first(where: { $0.id == reviewing.id })?.items != reviewing.items { try saveBatch(reviewing) }
            if close { self.reviewing = nil }
            return true
        } catch { message = "无法保存候选 · \(error.localizedDescription)"; return false }
    }

    func cancelImport() {
        guard let input = importing,
              importText.trimmed.isEmpty || confirm("放弃粘贴的清单？", "原始记录会保留。", action: "放弃") else { return }
        importing = nil
        importText = ""
        if let previous = input.editor, editor == nil, entries.contains(previous.entry) {
            if previous.isIdea != (page == .ideas) { switchPage(previous.isIdea ? .ideas : .tasks) }
            editor = previous
            expanded = input.expanded
            overviewOrigin = input.overview
        }
    }

    func saveBatch(_ batch: ImportBatch) throws {
        guard batch.snapshot.projectID == id else { throw UserError("这批候选属于其他项目。") }
        let index = batches.firstIndex(where: { $0.id == batch.id })
        try store.save(batch, updating: index != nil)
        if let index { batches[index] = batch }
        else { batches.insert(batch, at: 0) }
    }

    func importTasks(_ batch: ImportBatch) throws {
        guard batch.snapshot.projectID == id, let source = entries.first(where: { $0.id == batch.snapshot.id }) else {
            throw UserError("找不到原始条目。")
        }
        guard editor == nil else { throw UserError("请先保存当前正在编辑的内容。") }
        let ids = try store.confirm(batch, source: source, startingAt: nextRank)
        entries = try store.entries(in: id)
        batches = try store.batches(in: id)
        notebookResult = nil
        recentImport = ids
        reviewing = nil
    }
}
