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
    try await Task.sleep(for: .milliseconds(500))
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
