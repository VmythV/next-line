import AppKit
import Testing
@testable import Nextline

@MainActor
func exerciseWorkbench(_ model: Workspace, base: URL, window: WorkspaceWindow) async throws {
    let fm = FileManager.default
    let home = model.selected
    let folder = base.appendingPathComponent("常规工作量")
    for i in 1..<50 {
        let path = folder.appendingPathComponent("项目 \(i)")
        try fm.createDirectory(at: path, withIntermediateDirectories: true)
        let project = Project(directory: path)
        try model.store.save(project)
        model.spaces.append(try Space(project: project, store: model.store))
    }
    let space = model.spaces[1]
    let root = space.project.directory
    let original = base.appendingPathComponent("模板")
    try fm.createDirectory(at: original, withIntermediateDirectories: true)
    try await initializeGitFixture(original)
    for i in 0..<1000 {
        let file = original.appendingPathComponent("file-\(i).txt")
        try "文档 \(i)\n内容\n".write(to: file, atomically: false, encoding: .utf8)
    }
    _ = try await Git.run(original, ["add", "-A"])
    // Do not repack loose objects while the fixture is being copied.
    _ = try await Git.run(original, ["-c", "maintenance.auto=false", "commit", "-m", "baseline"])
    for i in 0..<20 {
        try "文档 \(i)\n外部更改\n".write(to: original.appendingPathComponent("file-\(i).txt"), atomically: false, encoding: .utf8)
    }
    for i in 0..<10 { try fm.copyItem(at: original, to: root.appendingPathComponent("repo-\(i)")) }
    let fixture = (0..<1500).map { index -> Entry in
        let idea = index >= 1000
        var entry = Entry(project: space.id, state: idea ? .idea : .todo,
                          title: (idea ? "灵感" : "任务") + " #\(index)", body: "## Markdown\n\n正文 \(index) · 验证搜索与存储")
        entry.rank = index
        if !idea { entry.acceptance = [.init(text: "精确验收 \(index) 项")] }
        return entry
    }
    try model.store.save(fixture)
    space.entries = try model.store.entries(in: space.id)
    home.activate()
    try await waitForCondition { home.currentPane?.currentDirectory != nil }
    model.select(space)
    let git = space.git
    try await waitForCondition { git.repositories.count == 10 && git.repositories.allSatisfy { $0.changes.count == 20 } }
    try #require(space.entries.count == 1500 && model.spaces.count == 50)
    print("Fixture projects=50 tasks=1000 ideas=500 repositories=10 files=10000 changes=200, scale=\(window.backingScaleFactor)x")
    func time() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
    func layout() async throws {
        try await Task.sleep(for: .milliseconds(1))
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }
    func report(_ name: String, _ timings: [Double]) {
        print("\(name) p95=\(percentile95(Array(timings.dropFirst(3)))) ms, n=\(timings.count - 3)")
    }
    var switching = [Double]()
    for _ in 0..<53 {
        model.select(home)
        try await waitForCondition(poll: .milliseconds(1)) { home.terminalFocused && home.deck.window === window }
        let mark = time()
        model.select(space)
        try await waitForCondition(poll: .milliseconds(1)) { space.terminalFocused && space.deck.window === window }
        try await layout()
        switching.append(time() - mark)
    }
    report("Project switch", switching)

    var records = [Double](), searches = [Double]()
    for i in 0..<53 {
        let mark = time()
        model.newRecord(.draft)
        try await waitForCondition(poll: .milliseconds(1)) { window.firstResponder is NSTextView }
        records.append(time() - mark)
        #expect(space.closeEditor())
        space.switchPage(.tasks)
        try await layout()
        let searching = time()
        space.notebook.query = "精确验收 \(i) 项"
        try await layout()
        let matches = space.sections()
        searches.append(time() - searching)
        try #require(matches[.todo]?.first?.id == fixture[i].id && matches[.todo]?.count == 1)
        space.clearFilters()
        try await layout()
    }
    report("New record focus", records)
    report("Search + layout", searches)

    try await waitForCondition { !git.scanning && git.repositories.count == 10 && space.terminalFocused }
    var panels = [Double]()
    for _ in 0..<53 {
        let mark = time()
        model.toggleGitShortcut()
        try await waitForCondition(poll: .milliseconds(1)) { git.focused && !space.terminalFocused }
        try await layout()
        panels.append(time() - mark)
        model.toggleGitShortcut()
        try await waitForCondition(poll: .milliseconds(1)) { space.terminalFocused }
        try await layout()
    }
    report("Open cached Git", panels)
    model.toggleGitShortcut()
    try await waitForCondition { git.focused && git.activeRepo?.worktree != nil }
    let repo = try #require(git.activeRepo)
    var diffs = [Double]()
    for i in 0..<53 {
        let change = repo.changes[i % repo.changes.count]
        let mark = time()
        git.show(repo, change, staged: false)
        try await waitForCondition(poll: .milliseconds(1)) { git.displayedDiff != nil && git.currentPath == change.path }
        try await layout()
        diffs.append(time() - mark)
        try #require(git.displayedDiff?.hunks.count == 1)
    }
    report("First small diff + layout", diffs)
    var refreshes = [Double]()
    let file = repo.root.appendingPathComponent("external.txt")
    for i in 0..<53 {
        if i.isMultiple(of: 2) { try "变更 \(i)".write(to: file, atomically: true, encoding: .utf8) }
        else { try fm.removeItem(at: file) }
        let mark = time()
        try await waitForCondition(poll: .milliseconds(5)) {
            git.activeRepo?.changes.contains { $0.path == file.lastPathComponent } == i.isMultiple(of: 2)
        }
        try await layout()
        refreshes.append(time() - mark)
    }
    report("Filesystem event to status + layout", refreshes)
    space.toggleGit()

    var imports = [Double]()
    for i in 0..<53 {
        let source = fixture[1000 + i]
        let items = (0..<20).map { Candidate(title: "批次 \(i) 任务 \($0)", body: "目标\n\n- [ ] 检查", acceptance: ["保持原内容"]) }
        let batch = ImportBatch(snapshot: source, items: items, existing: space.entries)
        try space.saveBatch(batch)
        space.reviewing = batch
        try await layout()
        let mark = time()
        try space.importTasks(batch)
        let ids = try #require(space.recentImport)
        space.showImported(ids)
        try await layout()
        imports.append(time() - mark)
        try #require(space.sections()[.todo]?.count == 20)
        let same = try model.store.confirm(batch, source: source, startingAt: 0)
        #expect(same == ids)
        space.resultIDs = nil
    }
    #expect(try model.store.entries(in: space.id).count == 1500 + 53 * 20)
    report("Import 20 + result layout", imports)
}
