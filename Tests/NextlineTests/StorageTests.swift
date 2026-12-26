import Foundation
import SQLite3
import Testing
@testable import Nextline

private func withDatabase(_ test: (Storage, Project) throws -> Void) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("Nextline-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try Storage(directory: root)
    let project = Project(directory: root)
    try store.save(project)
    try test(store, project)
}

private func execute(_ sql: String, at root: URL) throws {
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    try #require(sqlite3_open(root.appendingPathComponent("Nextline.sqlite").path, &db) == SQLITE_OK)
    try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
}

@Test @MainActor func canvasWriteFailurePreservesInput() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try Storage(directory: folder)
    let project = Project(directory: folder)
    try store.save(project)
    let space = try Space(project: project, store: store)
    space.begin(.draft)
    space.toggleCanvas()
    let editor = try #require(space.editor)
    editor.binding(\.body).wrappedValue = "\n    "
    #expect(!editor.dirty)
    #expect(editor.flush())
    #expect(try store.entries(in: project.id).isEmpty)
    try execute("CREATE TRIGGER deny BEFORE INSERT ON entries BEGIN SELECT RAISE(ABORT, 'disk full'); END", at: folder)
    editor.binding(\.body).wrappedValue = "第一版"
    let deadline = ContinuousClock.now + .seconds(1)
    while editor.saveError == nil && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(editor.saveError != nil)
    #expect(editor.dirty)
    editor.binding(\.body).wrappedValue = "第一版\n最后一行"
    space.toggleCanvas()
    #expect(!space.canvasOpen)
    #expect(!space.closeEditor(complete: true))
    #expect(space.editor === editor)
    #expect(try store.entries(in: project.id).isEmpty)
    try execute("DROP TRIGGER deny", at: folder)
    #expect(editor.flush())
    #expect(!editor.dirty && editor.saveError == nil)
    #expect(space.closeEditor(complete: true))
    let records = try Storage(directory: folder).entries(in: project.id)
    #expect(records.count == 1)
    #expect(records.first?.title == "第一版")
    #expect(records.first?.body == "第一版\n最后一行")
    #expect(records.first?.state == .idea)
}

@Test func nestedSplitsKeepPanes() throws {
    let a = UUID(), b = UUID(), c = UUID()
    let root = Split.pair(vertical: true, fraction: 0.4, first: .pane(a), second: .pane(b))
    let split = try #require(root.replacing(b, with: .pair(vertical: false, fraction: 0.5, first: .pane(b), second: .pane(c))))
    #expect(split.leaves == [a,b,c])
    #expect(split.replacing(c, with: nil) == root)
    #expect(split.replacing(a, with: nil)?.leaves == [b,c])
    #expect(try JSONDecoder().decode(Split.self, from: JSONEncoder().encode(split)) == split)
}

@Test @MainActor func draftKeepsLatestRevisionAcrossContinuousTypingAndReopen() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try Storage(directory: root)
    let project = Project(directory: root)
    try store.save(project)
    let space = try Space(project: project, store: store)
    space.begin(.draft)
    space.toggleCanvas()
    let draft = try #require(space.editor)
    var revisions = Set<Int>()
    var lastWrite = ContinuousClock.now
    for i in 0..<25 {
        draft.binding(\.body).wrappedValue += "连续记录 \(i)\n"
        try await Task.sleep(for: .milliseconds(100))
        if let revision = try store.entries(in: project.id).first?.revision, revisions.insert(revision).inserted {
            #expect(ContinuousClock.now - lastWrite < .milliseconds(1050))
            lastWrite = .now
        }
    }
    #expect(revisions.count >= 3)
    draft.binding(\.body).wrappedValue += "切换前的最后一个字"
    #expect(space.flush())
    space.deactivate()
    let reopened = try Space(project: project, store: Storage(directory: root))
    let last = try #require(reopened.entries.first)
    #expect(last.state == .draft && last.body == draft.entry.body)
    reopened.edit(last)
    #expect(reopened.closeEditor(complete: true))
    let idea = try #require(reopened.entries.first)
    #expect(idea.state == .idea)
    reopened.edit(idea)
    reopened.toggleCanvas()
    reopened.editor?.binding(\.body).wrappedValue += "\n继续补充"
    reopened.toggleCanvas()
    let saved = try store.entries(in: project.id)
    #expect(saved.count == 1)
    #expect(saved.first?.id == draft.entry.id)
    #expect(saved.first?.body.hasSuffix("继续补充") == true)
}

@Test @MainActor func pendingReviewSurvivesReopenAndAbandonStopsAutosave() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let project = Project(directory: root)
    let store = try Storage(directory: root)
    try store.save(project)
    let source = Entry(project: project.id, state: .doing, title: "待拆解")
    try store.save([source])
    let space = try Space(project: project, store: store)
    let batch = ImportBatch(snapshot: source, items: [Candidate(title: "预览")], existing: [])
    try space.saveBatch(batch)
    space.openImport(source)
    space.reviewing?.items[0].title = "保留编辑"
    space.reviewing?.items[0].body = "## 说明\n- [x] 已核对"
    try await waitForCondition {
        (try? store.batches(in: project.id).first?.items.first?.title) == "保留编辑"
    }
    let reopened = try Space(project: project, store: Storage(directory: root))
    reopened.openImport(source)
    let pending = try #require(reopened.reviewing)
    #expect(pending.items.first?.title == "保留编辑")
    #expect(pending.items.first?.body == space.reviewing?.items.first?.body)
    reopened.reviewing?.items[0].title = "即将放弃"
    try store.abandon(pending)
    reopened.reviewing = nil
    space.reviewing?.items[0].title = "旧编辑器的延迟保存"
    #expect(!space.saveReview())
    space.reviewing = nil
    try await Task.sleep(for: .milliseconds(430))
    #expect(try store.batches(in: project.id).isEmpty)
    #expect(try store.entries(in: project.id) == [source])
    #expect(throws: UserError.self) { try store.confirm(pending, source: source, startingAt: 0) }
}

@Test @MainActor func directConversionAndTaskLifecycle() throws {
    try withDatabase { store, project in
        let idea = Entry(project: project.id, state: .idea, title: "待整理", body: "保留原文")
        try store.save([idea])
        let space = try Space(project: project, store: store)
        space.convertToTask(idea)
        space.convertToTask(idea)
        space.begin(.todo)
        space.editor?.binding(\.title).wrappedValue = "手动新建"
        try #require(space.closeEditor(complete: true))
        let first = try #require(space.sections()[.todo]?.first)
        #expect(space.sources(of: first).first?.body == idea.body)
        #expect(space.entries.first { $0.id == idea.id }?.state == .decomposed)
        #expect(space.taskCount == 2)
        @MainActor func current() throws -> Entry { try #require(space.entries.first { $0.id == first.id }) }
        for state in [Entry.State.doing, .todo, .done, .todo] {
            space.move(try current(), to: state)
            #expect(try current().state == state)
            #expect(space.taskCount == (state == .done ? 1 : 2))
        }
        #expect(try current().firstStarted != nil)
        #expect(try current().completed == nil)
        #expect(space.modify(try current()) { $0.archived = true })
        #expect(space.taskCount == 1)
        #expect(space.sections()[.todo]?.map(\.title) == ["手动新建"])
        #expect(space.modify(try current()) { $0.archived = false })
        #expect(space.taskCount == 2)
        let reopened = try Space(project: project, store: Storage(directory: project.directory))
        #expect(reopened.taskCount == 2 && reopened.entries.count == 3)
    }
}

@Test @MainActor func convertFromCanvasKeepsLatestDraftAndSource() throws {
    try withDatabase { store, project in
        let space = try Space(project: project, store: store)
        space.begin(.draft)
        space.toggleCanvas()
        let editor = try #require(space.editor)
        space.convertToTask(editor.entry)
        #expect(space.canvasOpen && space.entries.isEmpty)
        editor.binding(\.body).wrappedValue = "  生成预览  \n保证内容完整"
        editor.binding(\.tags).wrappedValue = ["预览"]
        let draft = editor.entry
        space.convertToTask(draft)
        space.convertToTask(draft)
        #expect(space.editor == nil && !space.expanded && space.page == .tasks)
        let saved = try store.entries(in: project.id)
        #expect(saved.count == 2)
        let task = try #require(saved.first { $0.state == .todo })
        let source = try #require(saved.first { $0.state == .decomposed })
        #expect(task.title == "生成预览" && source.title == task.title)
        #expect(task.tags == draft.tags && task.body == draft.body)
        #expect(source.id == draft.id && source.body == draft.body && task.source == source.id)
        #expect(space.notebook.selected == task.id)
    }
}

@Test @MainActor func duplicateReviewReturnsToSavedCandidates() throws {
    try withDatabase { store, project in
        let source = Entry(project: project.id, state: .idea, title: "导出")
        let task = Entry(project: project.id, state: .todo, title: "检查文件名")
        try store.save([source, task])
        let space = try Space(project: project, store: store)
        let batch = ImportBatch(snapshot: source, items: [Candidate(title: task.title)], existing: space.entries)
        try space.saveBatch(batch)
        space.switchPage(.ideas)
        space.notebook.query = "导出"
        space.edit(source)
        space.convertToTask(source)
        #expect(space.editor?.entry == source && space.entries.count == 2)
        try #require(space.closeEditor())
        let original = space.notebook
        space.openImport(source)
        space.reviewing?.items[0].body = "待核对的内容"
        space.edit(task, from: .review(batch.id))
        #expect(space.reviewing == nil)
        let editor = try #require(space.editor)
        editor.binding(\.title).wrappedValue = ""
        #expect(!space.closeEditor())
        #expect(space.reviewing == nil && space.editor === editor)
        editor.binding(\.title).wrappedValue = "检查导出的文件名"
        try #require(space.closeEditor())
        #expect(space.reviewing?.id == batch.id)
        #expect(space.reviewing?.items.first?.body == "待核对的内容")
        #expect(space.page == .ideas && space.notebook == original)
        #expect(try store.entries(in: project.id).contains(editor.entry))
    }
}

@Test @MainActor func notebookRevealsNewEntriesWithoutOverwritingFilters() throws {
    try withDatabase { store, project in
        let old = Entry(project: project.id, state: .done, title: "旧任务")
        let idea = Entry(project: project.id, state: .idea, title: "准备导出")
        try store.save([old, idea])
        let space = try Space(project: project, store: store)
        space.switchPage(.tasks)
        space.notebook = NotebookState(query: "旧", filter: .done, collapsed: [.todo], selected: old.id)
        let original = space.notebook
        space.switchPage(.ideas)
        space.convertToTask(idea)
        #expect(space.page == .tasks)
        #expect(space.sections()[.todo]?.first?.source == idea.id)
        space.clearFilters()
        #expect(space.notebook == original)
        space.begin(.todo)
        space.editor?.binding(\.title).wrappedValue = "手动添加"
        try #require(space.closeEditor(complete: true))
        #expect(space.sections()[.todo]?.map(\.title) == ["手动添加"])
        space.clearFilters()
        #expect(space.notebook == original)
        space.switchPage(.ideas)
        space.notebook.collapsed = [.idea]
        space.begin(.draft)
        space.editor?.binding(\.body).wrappedValue = "继续写灵感"
        try #require(space.closeEditor(complete: true))
        #expect(space.page == .ideas && !space.notebook.collapsed.contains(.idea))
        space.clearFilters()
        #expect(space.notebook.collapsed == [.idea])
    }
}

@Test @MainActor func notebookKeepsPhraseMatchingWhileGlobalSearchCombinesTerms() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try Storage(directory: directory)
    let project = Project(directory: directory)
    try store.save(project)
    let tasks = [1, 11].map { number in
        var entry = Entry(project: project.id, state: .todo, title: "交付")
        entry.tags = ["QA"]
        entry.acceptance = [.init(text: "精确验收 \(number) 项")]
        return entry
    }
    try store.save(tasks)
    let space = try Space(project: project, store: store)
    space.notebook.query = "精确验收 1 项"
    #expect(space.sections()[.todo]?.map(\.id) == [tasks[0].id])
    space.notebook.query = "#qa"
    #expect(space.sections()[.todo]?.count == 2)
    let query = OverviewQuery(mode: .search, text: "#qa 交付 11")
    #expect(try await query.results(tasks, archived: []).map(\.id) == [tasks[1].id])
}

@Test @MainActor func notebookRestoresPageAndFiltersAfterImport() throws {
    try withDatabase { store, project in
        let idea = Entry(project: project.id, state: .idea, title: "导出")
        var tasks = ["匹配 A", "其他", "匹配 B"].enumerated().map { rank, title in
            var entry = Entry(project: project.id, state: .todo, title: title)
            entry.rank = rank
            return entry
        }
        tasks[1].acceptance = [.init(text: "目标目录保留")]
        try store.save(tasks + [idea])
        let space = try Space(project: project, store: store)
        space.notebook.query = "目标目录"
        #expect(space.sections()[.todo]?.map(\.title) == ["其他"])
        space.notebook.query = "匹配"
        space.notebook.filter = .todo
        #expect(space.moveTodo(tasks[2].id, to: tasks[0].id))
        #expect(space.sections()[.todo]?.map(\.title) == ["匹配 B", "匹配 A"])
        space.notebook.collapsed = [.done]
        let savedTasks = space.notebook
        space.switchPage(.ideas)
        space.notebook.query = "导出"
        space.edit(idea)
        #expect(space.closeEditor())
        let batch = ImportBatch(snapshot: idea, items: [Candidate(title: "验证结果")], existing: space.entries)
        try space.saveBatch(batch)
        try space.importTasks(batch)
        let ids = try #require(space.recentImport)
        try space.importTasks(batch)
        #expect(space.recentImport == ids)
        #expect(space.taskCount == 4)
        space.showImported(ids)
        #expect(space.page == .tasks)
        #expect(space.sections()[.todo]?.map(\.title) == ["验证结果"])
        space.clearFilters()
        #expect(space.page == .ideas)
        #expect(space.notebook.query == "导出")
        #expect(space.notebook.selected == idea.id)
        #expect(space.flush())
        let recovered = try Space(project: #require(store.projects().first), store: store)
        #expect(recovered.notebook == space.notebook)
        recovered.switchPage(.tasks)
        #expect(recovered.notebook == savedTasks)
        recovered.clearFilters()
        #expect(recovered.sections()[.todo]?.map(\.rank) == [0, 1, 2, 3])
    }
}

@Test @MainActor func splitReplacesGroupedTaskInPlaceAndPreservesSource() throws {
    try withDatabase { store, project in
        let root = Entry(project: project.id, state: .doing, title: "导出")
        try store.save([root])
        let space = try Space(project: project, store: store)
        let batch = ImportBatch(snapshot: root, items: ["A", "B", "C"].map { Candidate(title: $0) }, existing: [])
        try space.saveBatch(batch)
        try space.importTasks(batch)
        #expect(space.taskCount == 3)
        #expect(space.sections()[.group]?.first?.splitState == .doing)
        let child = try #require(space.entries.first { $0.title == "B" })
        let nested = ImportBatch(snapshot: child, items: [Candidate(title: "B1"), Candidate(title: "B2")], existing: space.entries)
        try space.saveBatch(nested)
        #expect(space.modify(child) { $0.archived = true })
        #expect(throws: UserError.self) { try space.importTasks(nested) }
        #expect(throws: UserError.self) { try store.confirm(nested, source: child, startingAt: 0) }
        let archived = try #require(space.entries.first { $0.id == child.id })
        #expect(space.modify(archived) { $0.archived = false; $0.body = "新说明" })
        try space.importTasks(nested)
        let children = try #require(space.sections()[.todo])
        #expect(children.map(\.title) == ["A", "B1", "B2", "C"])
        #expect(children.allSatisfy { $0.group == root.id })
        #expect(children[1].source == child.id)
        #expect(space.sources(of: children[1]).map(\.id) == [child.id, root.id])
        #expect(space.progress(for: root) == "已完成 0 / 4")
        #expect(space.entries.first { $0.id == child.id }?.state == .replaced)
        #expect(space.batches.first { $0.id == nested.id }?.snapshot.body == "")
        #expect(space.taskCount == 4)
        space.move(children[1], to: .done)
        #expect(space.progress(for: root) == "已完成 1 / 4")
        #expect(space.taskCount == 3)
        let completed = try #require(space.sections()[.done]?.first)
        #expect(completed.completed != nil)
        space.move(completed, to: .todo)
        #expect(space.taskCount == 4)
        #expect(space.sections()[.todo]?.last?.completed == nil)
    }
}

@Test @MainActor func foreignImportCannotTargetAnotherProject() throws {
    try withDatabase { store, project in
        let other = Project(directory: project.directory.appendingPathComponent("B"))
        try store.save(other)
        let idea = Entry(project: project.id, state: .idea, title: "只属于 A")
        try store.save([idea])
        let batch = ImportBatch(snapshot: idea, items: [Candidate(title: "任务")], existing: [])
        let b = try Space(project: other, store: store)
        b.openImport(idea)
        b.edit(idea)
        b.convertToTask(idea)
        #expect(!b.modify(idea) { $0.archived = true })
        #expect(b.importing == nil && b.editor == nil)
        #expect(throws: UserError.self) { try b.saveBatch(batch) }
        #expect(throws: UserError.self) { try b.importTasks(batch) }
        #expect(try store.entries(in: project.id) == [idea])
        #expect(try store.entries(in: other.id).isEmpty)
        #expect(try store.batches(in: project.id).isEmpty)
    }
}

@Test func olderSaveCannotReplaceDraft() throws {
    try withDatabase { store, project in
        var draft = Entry(project: project.id, state: .draft, body: "项目 A")
        let old = draft
        draft.revision += 1
        draft.body = "最后一个字"
        try store.save([draft])
        #expect(throws: UserError.self) { try store.save([old]) }
        let reopened = try Storage(directory: project.directory)
        #expect(try reopened.entries(in: project.id).first?.body == "最后一个字")
        #expect(try reopened.entries(in: UUID()).isEmpty)
    }
}

@Test func importIsAtomicAndIdempotent() throws {
    try withDatabase { store, project in
        let note = Entry(project: project.id, state: .doing, title: "导出")
        try store.save([note])
        let items = try ImportParser.parse(#"{"tasks":[{"title":"选择文件","acceptance":["不覆盖"]},{"title":"确认导出"}]}"#)
        let batch = ImportBatch(snapshot: note, items: items, existing: [note])
        try store.save(batch)
        try execute("CREATE TRIGGER deny BEFORE INSERT ON entries WHEN NEW.revision=0 BEGIN SELECT RAISE(ABORT, 'disk full'); END",
                    at: project.directory)
        #expect(throws: (any Error).self) { try store.confirm(batch, source: note, startingAt: 1) }
        #expect(try store.entries(in: project.id) == [note])
        #expect(try store.batches(in: project.id).first?.result == nil)
        try execute("DROP TRIGGER deny", at: project.directory)
        let saved = try store.confirm(batch, source: note, startingAt: 1)
        #expect(saved.count == 2)
        #expect(try store.confirm(batch, source: note, startingAt: 1) == saved)
        let all = try store.entries(in: project.id)
        #expect(all.count == 3)
        #expect(all.first(where: { $0.id == note.id })?.state == .group)
        #expect(all.filter { $0.group == note.id }.count == 2)
        #expect(try store.batches(in: project.id).first?.result == saved)
    }
}

@Test func parsesOnlyTopLevelList() throws {
    let fence = String(repeating: "\u{60}", count: 3)
    let raw = "- [ ] 选择目录\n  取消后退出\n- [x] 完成\n\n\(fence)\n- 示例\n\(fence)"
    let items = try ImportParser.parse(raw)
    #expect(items.count == 2)
    #expect(items.first?.title == "选择目录")
    #expect(items.first?.body == "取消后退出")
    #expect(items.last?.selected == false)
    #expect(throws: UserError.self) { try ImportParser.parse("只给了问题？") }
    #expect(throws: UserError.self) { try ImportParser.parse("{oops") }
}

@Test func importKeepsValidFieldsAndExcludesQuestionsAndCode() throws {
    #expect(throws: UserError.self) { try ImportParser.parse("- 是否支持导出？\n- Which format?") }
    #expect(throws: UserError.self) { try ImportParser.parse("    - 只是一段缩进代码") }
    let markdown = "1. 需要确认吗？\r\n2. 实现导出\r\n   - 保留原文\r\n   - 不覆盖\r\n3. 结果汇总"
    let tasks = try ImportParser.parse(markdown)
    #expect(tasks.map(\.title) == ["实现导出", "结果汇总"])
    #expect(tasks[0].body.contains("不覆盖"))
    let fence = String(repeating: "\u{60}", count: 3)
    let json = #"[{"title":"A","description":123,"acceptance":["保留",false]},{"title":"B"},null]"#
    var items = try ImportParser.parse(fence + "json\n" + json + "\n" + fence)
    #expect(items.map(\.selected) == [false, true, false])
    #expect(items[0].acceptance == ["保留"])
    #expect(items[0].problem?.contains("第 1 项") == true)
    #expect(items[2].problem?.contains("第 3 项") == true)
    let source = Entry(project: UUID(), state: .idea, title: "示例")
    items[0].selected = true
    var batch = ImportBatch(snapshot: source, items: items, existing: [])
    batch.items[0].selected = true
    #expect(throws: UserError.self) { try batch.entries(for: source, startingAt: 0) }
    batch.items[0].problem = nil
    #expect(try batch.entries(for: source, startingAt: 0).map(\.title) == ["A", "B"])
}

@Test func untrustedImportUsesProjectAndFlagsDuplicates() throws {
    let project = UUID()
    let source = Entry(project: project, state: .idea, title: "批量导出")
    let existing = Entry(project: project, state: .todo, title: "Write   File")
    let raw = #"[{"title":" write FILE "},{"title":"导出","state":"done","project":"elsewhere","command":"unexpected"},{"title":"导出"},{"title":""}]"#
    let batch = ImportBatch(snapshot: source, items: try ImportParser.parse(raw), existing: [source, existing])
    #expect(batch.items.map(\.selected) == [false, true, false, false])
    let tasks = try batch.entries(for: source, startingAt: 4)
    #expect(tasks.count == 1)
    #expect(tasks.first?.projectID == project)
    #expect(tasks.first?.state == .todo)
    #expect(tasks.first?.source == source.id)
    #expect(tasks.first?.rank == 4)
}

@Test func backupsRestorePendingWorkAndRotateOnlyDailyCopies() throws {
    try withDatabase { store, project in
        var entry = Entry(project: project.id, state: .idea, title: "备份时的文字")
        try store.save([entry])
        let batch = ImportBatch(snapshot: entry, items: [Candidate(title: "候选任务")], existing: [])
        try store.save(batch)
        let date = Date.now
        let day = try store.backup(manual: false, date: date)
        let manual = try store.backup(manual: true, date: date)
        let attributes = try FileManager.default.attributesOfItem(atPath: manual.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        entry.revision += 1
        entry.title = "后面修改过"
        try store.save([entry])
        try store.abandon(batch)
        #expect(try store.backup(manual: false, date: date) == day)
        for file in [day, manual] {
            let restore = store.directory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: restore, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: file, to: restore.appendingPathComponent("Nextline.sqlite"))
            let restored = try Storage(directory: restore)
            #expect(try restored.projects() == [project])
            #expect(try restored.entries(in: project.id) == [batch.snapshot])
            #expect(try restored.batches(in: project.id).map(\.id) == [batch.id])
            #expect(try restored.confirm(batch, source: batch.snapshot, startingAt: 0).count == 1)
        }
        let unrelated = store.backups.appendingPathComponent("保留.sqlite")
        try Data("原文件".utf8).write(to: unrelated)
        for offset in 1...9 {
            _ = try store.backup(manual: false, date: Calendar.current.date(byAdding: .day, value: offset, to: date)!)
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: store.backups.path)
        #expect(names.filter { $0.hasPrefix("Daily-") }.count == 7)
        #expect(!names.contains(day.lastPathComponent))
        #expect(names.contains(manual.lastPathComponent))
        let rolledBack = try store.backup(manual: false, date: date)
        #expect(FileManager.default.fileExists(atPath: rolledBack.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.backups.path).filter { $0.hasPrefix("Daily-") }.count == 7)
        #expect(try String(contentsOf: unrelated, encoding: .utf8) == "原文件")
        #expect(try store.entries(in: project.id) == [entry])
    }
}

@Test func backupRejectsRedirectedDirectoryAndCorruptExistingCopy() throws {
    try withDatabase { store, _ in
        let files = FileManager.default
        let other = store.directory.appendingPathComponent("unrelated")
        try files.createDirectory(at: other, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: store.backups, withDestinationURL: other)
        #expect(throws: (any Error).self) { try store.backup(manual: false) }
        #expect(try files.contentsOfDirectory(atPath: other.path).isEmpty)
        try files.removeItem(at: store.backups)
        let daily = try store.backup(manual: false)
        try Data().write(to: daily)
        #expect(throws: UserError.self) { try store.backup(manual: false) }
        #expect(try Data(contentsOf: daily).isEmpty)
        let manual = try store.backup(manual: true)
        #expect(!(try Data(contentsOf: manual)).isEmpty)
    }
}

@Test func portableExportPreservesMarkdownAndExcludesWorkspaceSettings() throws {
    var project = Project(directory: URL(fileURLWithPath: "/private/tmp/test/Example"))
    project.gitDrafts = ["repo": "private-commit"]
    var task = Entry(project: project.id, state: .done, title: "中文", body: "**保留**\n换行")
    task.acceptance = [.init(text: "正常退出", checked: true), .init(text: "重开")]
    task.archived = true
    let draft = Entry(project: project.id, state: .draft, body: "未完成")
    let export = NotebookExport(project: project.name, entries: [draft, task])
    let data = try export.data(json: true)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let result = try decoder.decode(NotebookExport.self, from: data)
    #expect(result.entries.map(\.id) == [draft.id, task.id])
    #expect(result.entries.last?.acceptance == task.acceptance)
    #expect(!String(decoding: data, as: UTF8.self).contains("private-commit"))
    #expect(!String(decoding: data, as: UTF8.self).contains(project.path))
    let text = String(decoding: try export.data(json: false), as: UTF8.self)
    #expect(text.contains("## 未完成") && text.contains("已归档"))
    #expect(text.contains("**保留**\n换行") && text.contains("- [x] 正常退出\n- [ ] 重开"))
}

@Test func invalidBackupLeavesExistingCopiesAlone() throws {
    try withDatabase { store, project in
        let original = try store.backup(manual: true)
        let bytes = try Data(contentsOf: original)
        try store.save([Entry(project: project.id, state: .todo, title: "测试")])
        try execute("PRAGMA foreign_keys = OFF; UPDATE entries SET project = 'missing'", at: store.directory)
        #expect(throws: UserError.self) { try store.backup(manual: false) }
        #expect(try Data(contentsOf: original) == bytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.backups.path) == [original.lastPathComponent])
    }
}

@Test @MainActor func dailyBackupStartsAfterFirstSavedNote() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try Storage(directory: root)
    let workspace = try Workspace(store: store, home: root)
    workspace.backup()
    #expect(!workspace.backingUp)
    workspace.selected.begin(.draft)
    workspace.selected.editor?.binding(\.body).wrappedValue = "跨日验证"
    try #require(workspace.selected.flush())
    workspace.backup()
    let deadline = ContinuousClock.now + .seconds(4)
    while workspace.backingUp && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(workspace.lastBackup != nil)
    #expect(try FileManager.default.contentsOfDirectory(atPath: store.backups.path).count == 1)
    workspace.backup()
    #expect(!workspace.backingUp)
}
