import Foundation
import Testing
@testable import Nextline

@Test func todayIncludesOpenWorkAcrossProjectsAndRollsOver() async throws {
    let a = UUID(), b = UUID(), inactive = UUID()
    let now = Date.now
    let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now)!
    let unscheduled = Entry(project: a, state: .todo, title: "以后处理")
    var carried = Entry(project: a, state: .todo, title: "昨天的计划")
    carried.plannedDay = yesterday
    var high = Entry(project: b, state: .todo, title: "今天")
    high.plannedDay = now
    high.priority = .high
    var done = Entry(project: b, state: .todo, title: "完成于今天")
    done.move(to: .done, at: now)
    var earlier = Entry(project: a, state: .todo, title: "昨天完成")
    earlier.move(to: .done, at: yesterday)
    var archived = Entry(project: b, state: .doing, title: "已归档")
    archived.archived = true
    let hidden = Entry(project: inactive, state: .doing, title: "归档项目")
    let active = Entry(project: a, state: .doing, title: "进行中")
    let data = [archived, done, unscheduled, active, earlier, carried, high, hidden]
    let query = OverviewQuery(mode: .today, date: now)
    let hits = try await query.results(data, archived: [inactive])
    #expect(hits.first?.id == high.id)
    #expect(hits.last?.id == done.id)
    #expect(Set(hits.map(\.id)) == [active.id, carried.id, high.id, done.id])
    var archivedTodo = unscheduled
    archivedTodo.archived = true
    let available = OverviewQuery(mode: .choose, includeArchived: true, date: now)
    let choices = try await available.results(data + [archivedTodo, Entry(project: inactive, state: .todo)], archived: [inactive])
    #expect(choices == [unscheduled])
    high.organize(priority: .high, tags: [], today: false)
    #expect(try await query.results([high], archived: []).isEmpty)
    carried.organize(priority: .normal, tags: ["沿用"], today: true)
    #expect(carried.plannedDay == yesterday && carried.planAction == "移出今天")
    carried.togglePlan()
    #expect(try await query.results([carried], archived: []).isEmpty)
    carried.togglePlan()
    #expect(carried.planned(on: now))
}

@Test @MainActor func todayDraftAndReopeningKeepThePlan() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try Storage(directory: root)
    let workspace = try Workspace(store: store, home: root)
    let space = workspace.selected
    workspace.reveal(nil, from: OverviewQuery(mode: .today))
    #expect(space.editor?.entry.planned(on: .now) == true)
    #expect(!space.closeEditor(complete: true))
    #expect(workspace.overview == nil)
    try #require(space.closeEditor())
    #expect(workspace.overview?.mode == .today)
    #expect(try store.entries(in: space.id).isEmpty)

    var ongoing = Entry(project: space.id, state: .doing, title: "临时任务")
    ongoing.move(to: .done)
    try store.save([ongoing])
    space.accept(ongoing)
    space.move(ongoing, to: .todo, keepToday: true)
    let reopened = try #require(try store.entries(in: space.id).first)
    #expect(reopened.completed == nil && reopened.planned(on: .now))
}

@Test func globalSearchMatchesAcrossFieldsAndRespectsArchive() async throws {
    let a = UUID(), b = UUID()
    var first = Entry(project: a, state: .todo, title: "开发", body: "转存 Markdown")
    let tags = Entry.normalizedTags(" #Git,git，Swift  中文、C# #")
    #expect(tags == ["Git", "Swift", "中文", "C#"])
    first.organize(priority: .low, tags: tags, today: false)
    first.acceptance = [.init(text: "校验中文标点")]
    let second = Entry(project: b, state: .idea, title: "开发", body: "留作参考")
    var archived = Entry(project: a, state: .done, title: "开发文档")
    archived.archived = true
    let replaced = Entry(project: a, state: .replaced, title: "开发")
    var query = OverviewQuery(mode: .search, text: "#git 标点 markdown")
    let records = [first, second, archived, replaced]
    #expect(query.excerpt(first)?.contains("Markdown") == true)
    var long = first
    long.body = String(repeating: "一", count: 12_000) + "标点"
    #expect(query.excerpt(long)?.hasSuffix("标点") == true)
    #expect(try await query.results(records, archived: []).map(\.id) == [first.id])
    query.text = "开发"
    #expect(try await query.results(records, archived: [b]).map(\.id) == [first.id])
    query.includeArchived = true
    #expect(try await query.results(records, archived: [b]).count == 3)
    query.page = .ideas
    #expect(try await query.results(records, archived: [b]).map(\.id) == [second.id])
    let export = NotebookExport(project: "测试", entries: [first])
    let markdown = String(decoding: try export.data(json: false), as: UTF8.self)
    #expect(markdown.contains("#Swift") && markdown.contains("优先级 · 低"))
}

@Test @MainActor func taskPlanningPersistsAndSurvivesImport() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try Storage(directory: root)
    let workspace = try Workspace(store: store, home: root)
    let space = workspace.selected
    space.begin(.todo)
    let editor = try #require(space.editor)
    editor.binding(\.title).wrappedValue = "任务"
    editor.organize(priority: .high, tags: ["性能"], today: true)
    try #require(space.closeEditor(complete: true))
    let task = try #require(store.entries(in: space.id).first)
    #expect(task.planned(on: .now) && task.tags == ["性能"] && task.priority == .high)
    space.notebook.priority = .low
    #expect(space.sections().isEmpty)
    space.notebook.priority = .high
    space.notebook.query = "#性能"
    #expect(space.sections()[.todo]?.first == task)
    let batch = ImportBatch(snapshot: task, items: [Candidate(title: "压测")], existing: [task])
    try space.saveBatch(batch)
    try space.importTasks(batch)
    let child = try #require(space.entries.first { $0.group == task.id })
    #expect(child.plannedDay == task.plannedDay && child.tags == task.tags && child.priority == task.priority)
    try #require(space.flush())
    let fresh = try Workspace(store: Storage(directory: root), home: root)
    #expect(fresh.selected.notebook.priority == .high)
    #expect(fresh.selected.sections()[.todo]?.first == child)
    fresh.showOverview(.today)
    #expect(fresh.overview?.mode == .today)
    fresh.reveal(child, from: try #require(fresh.overview))
    #expect(fresh.selected.editor?.entry == child)
}

@Test @MainActor func customPromptIsScopedRedactedAndSinglePass() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try Storage(directory: folder)
    let project = Project(directory: folder)
    try store.save(project)
    let space = try Space(project: project, store: store)
    let template = "只给出 Markdown\n{{项目}} · {{类型}} · {{标题}}\n{{正文}}\n{{验收条件}}"
    try space.saveTemplate(template)
    #expect(try store.projects().first?.promptTemplate == template)
    #expect(throws: UserError.self) { try space.saveTemplate("只写 {{标题}}") }
    #expect(space.project.promptTemplate == template)
    var entry = Entry(project: project.id, state: .todo, title: "标题 {{正文}}", body: "只出现一次 \(project.path)")
    entry.acceptance = [.init(text: "路径不外泄")]
    let text = PromptTemplate.render(template, project: space.project, entry: entry)
    #expect(text.contains("任务 · 标题 {{正文}}"))
    #expect(text.components(separatedBy: "只出现一次").count == 2)
    #expect(text.contains("- 路径不外泄") && !text.contains(project.path))
    let other = Project(directory: folder.appendingPathComponent("另一个项目"))
    #expect(other.promptTemplate == nil)
    try space.saveTemplate(PromptTemplate.standard)
    #expect(try store.projects().first?.promptTemplate == nil)
}
