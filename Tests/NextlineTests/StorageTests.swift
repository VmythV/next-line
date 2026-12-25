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
