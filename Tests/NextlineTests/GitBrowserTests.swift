import Foundation
import Testing
@testable import Nextline

@Test func gitHistoryFiltersRootMergeAndLiteralRename() async throws {
    try await repository { root in
        let empty = await Git.status(root)
        #expect(try await Git.history(empty, filter: HistoryFilter()).commits.isEmpty)
        let name = ":(glob)*\n旧"
        try "line 1\n".write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        _ = try await Git.run(root, ["add", "--", name])
        _ = try await Git.run(root, ["commit", "--author=Alice <alice@example.invalid>", "-m", "Start [v1]"])
        _ = try await Git.run(root, ["tag", "v1"])
        _ = try await Git.run(root, ["switch", "-c", "export"])
        _ = try await Git.run(root, ["mv", "--", name, "-new file"])
        _ = try await Git.run(root, ["commit", "-m", "重命名"])
        _ = try await Git.run(root, ["switch", "main"])
        _ = try await Git.run(root, ["commit", "--allow-empty", "-m", "main only"])
        _ = try await Git.run(root, ["merge", "--no-ff", "-m", "合并导出", "export"])
        let repo = await Git.status(root)
        let first = try await Git.history(repo, filter: HistoryFilter(), count: 2)
        let next = try await Git.history(repo, filter: HistoryFilter(), skip: 2, count: 2)
        #expect(first.more && !next.more)
        let commits = first.commits + next.commits
        try #require(commits.count == 4)
        let merge = commits[0], base = commits[3]
        #expect(merge.parents.count == 2 && base.refs.contains("v1"))
        let graph = CommitGraph(commits)
        #expect(graph.width == 2)
        #expect(graph.rows[merge.oid]?.parents == [0, 1])
        #expect(graph.rows[base.oid]?.incoming == true)
        #expect(graph.rows[base.oid]?.parents == [])
        let filter = HistoryFilter(branch: "refs/heads/export", author: "alice", keyword: "[V1]", path: name)
        #expect(try await Git.history(repo, filter: filter).commits.map(\.oid) == [base.oid])
        let exact = HistoryFilter(branch: filter.branch, hash: base.shortID.uppercased(), path: name)
        #expect(try await Git.history(repo, filter: exact).commits.map(\.oid) == [base.oid])
        let unrelated = HistoryFilter(branch: filter.branch, hash: merge.shortID)
        #expect(try await Git.history(repo, filter: unrelated).commits.isEmpty)
        #expect(try await Git.history(repo, filter: HistoryFilter(path: "*")).commits.isEmpty)
        #expect(try await Git.history(repo, filter: HistoryFilter(branch: filter.branch)).commits.count == 2)
        await #expect(throws: UserError.self) { try await Git.history(repo, filter: HistoryFilter(hash: "--all")) }
        let initial = try #require(try await Git.files(base).first)
        #expect(initial.path == name && initial.xy == "A")
        #expect(String(decoding: try await Git.patch(base, file: initial), as: UTF8.self).contains("+line 1"))
        let rename = try #require(try await Git.files(merge).first)
        #expect(rename.original == name && rename.path == "-new file")
        #expect(try await Git.files(merge, from: base) == [rename])
        let patch = try await Git.patch(merge, from: base, file: rename)
        #expect(String(decoding: patch, as: UTF8.self).contains("rename to -new file"))
        try await Git.switchBranch(repo, to: .create("release", from: base))
        #expect(await Git.status(root).head == base.oid)
    }
}

@Test func gitBranchTrackingAndLinkedWorktree() async throws {
    try await repository { root in
        let initial = await Git.status(root)
        try await Git.switchBranch(initial, to: .create("trunk", from: nil))
        _ = try await Git.run(root, ["commit", "--allow-empty", "-m", "base"])
        try await addTestRemote(root)
        _ = try await Git.run(root, ["push", "origin", "HEAD:refs/heads/feat/导出"])
        let child = root.appendingPathComponent("linked")
        _ = try await Git.run(root, ["worktree", "add", "-b", "occupied", child.path])
        let repo = await Git.status(root)
        let branches = try await Git.branches(repo)
        let occupied = try #require(branches.first { $0.name == "occupied" })
        let linked = URL(fileURLWithPath: occupied.occupiedPath)
        #expect(linked.resolvingSymlinksInPath().path == child.resolvingSymlinksInPath().path)
        await #expect(throws: UserError.self) { try await Git.switchBranch(repo, to: .local(occupied)) }
        for bad in ["-f", "@{-1}", "HEAD", "a..b", "x y", "refs/heads/x"] {
            await #expect(throws: UserError.self) { try await Git.switchBranch(repo, to: .create(bad, from: nil)) }
        }
        let remote = try #require(branches.first { $0.remote })
        try await Git.switchBranch(repo, to: .track("local/export", from: remote))
        let current = await Git.status(root)
        #expect(current.upstream == "origin/feat/导出")
        #expect(current.branch == "local/export" && repo.draftKey != current.draftKey)
        let trunk = try #require(try await Git.branches(current).first { $0.name == "trunk" })
        #expect(trunk.recent != nil)
        _ = try await Git.run(root, ["commit", "--allow-empty", "-m", "advance"])
        _ = try await Git.run(root, ["branch", "-f", "trunk", "HEAD"])
        let advanced = await Git.status(root)
        await #expect(throws: UserError.self) { try await Git.switchBranch(advanced, to: .local(trunk)) }
        #expect(await Git.status(root).branch == "local/export")
    }
}

@Test func gitBranchRefusesOverlappingChangesAndIgnoredFiles() async throws {
    try await repository { root in
        let file = root.appendingPathComponent("notes"), ignored = root.appendingPathComponent(".env")
        try "base".write(to: file, atomically: true, encoding: .utf8)
        try ".env\n".write(to: root.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        _ = try await Git.run(root, ["add", "--all"])
        _ = try await Git.run(root, ["commit", "-m", "base"])
        _ = try await Git.run(root, ["switch", "-c", "other"])
        try "other".write(to: file, atomically: true, encoding: .utf8)
        try "tracked".write(to: ignored, atomically: true, encoding: .utf8)
        _ = try await Git.run(root, ["add", "-f", ".env", "notes"])
        _ = try await Git.run(root, ["commit", "-m", "other"])
        _ = try await Git.run(root, ["switch", "main"])
        try "dirty".write(to: file, atomically: true, encoding: .utf8)
        let dirty = await Git.status(root)
        let other = try #require(try await Git.branches(dirty).first { $0.name == "other" })
        await #expect(throws: UserError.self) { try await Git.switchBranch(dirty, to: .local(other)) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "dirty")
        try await Git.stash(dirty, message: "save", includeUntracked: false)
        try "private".write(to: ignored, atomically: true, encoding: .utf8)
        let clean = await Git.status(root)
        await #expect(throws: UserError.self) { try await Git.switchBranch(clean, to: .local(other)) }
        #expect(try String(contentsOf: ignored, encoding: .utf8) == "private")
        #expect(await Git.status(root).branch == "main")
        try FileManager.default.removeItem(at: ignored)
        try await Git.switchBranch(clean, to: .local(other))
        let stash = try #require(try await Git.stashes(clean).first)
        let switched = await Git.status(root)
        await #expect(throws: UserError.self) { try await Git.applyStash(switched, stash) }
        let session = try await Git.mergeSession(switched)
        #expect(!session.canContinue && session.source == nil)
        await #expect(throws: UserError.self) { try await Git.abortMerge(session) }
        let conflict = try await Git.conflict(session, file: try #require(session.conflicts.first))
        try await Git.resolve(conflict, result: conflict.incoming)
        let resolved = await Git.status(root)
        #expect(resolved.head == switched.head && !resolved.merging)
        #expect(resolved.stagedChanges.map(\.path) == ["notes"])
        #expect(try String(contentsOf: file, encoding: .utf8) == "dirty")
        #expect(try await Git.stashes(switched).map(\.id) == [stash.id])
    }
}

@Test func gitStashCrossRepositoryWorkflow() async throws {
    try await repository { root in
        let repos = try await makeNoteKit(root)
        let app = repos[0], api = repos[1], docs = repos[2]
        let before = try await Git.prepareCommit(app)
        try await Git.switchBranch(api, to: .create("fix/export", from: nil))
        let branch = await Git.status(api.root)
        let loose = api.root.appendingPathComponent("-new 资源.md")
        try "unsaved".write(to: loose, atomically: true, encoding: .utf8)
        let changed = await Git.status(api.root)
        await #expect(throws: UserError.self) { try await Git.stash(branch, message: "stale", includeUntracked: true) }
        try await Git.stash(changed, message: "接口调整", includeUntracked: false)
        #expect(await Git.status(api.root).changes.map(\.path) == ["-new 资源.md"])
        let saved = try #require(try await Git.stashes(branch).first)
        #expect(String(decoding: try await Git.stashDiff(saved), as: UTF8.self).contains("ExportAPI.swift"))
        try await Git.stash(await Git.status(api.root), message: "新增资源", includeUntracked: true)
        let clean = await Git.status(api.root)
        #expect(!clean.dirty)
        let all = try await Git.stashes(clean)
        try #require(all.count == 2)
        #expect(String(decoding: try await Git.stashDiff(all[0]), as: UTF8.self).contains("+unsaved"))
        await #expect(throws: UserError.self) { try await Git.dropStash(clean, saved) }
        #expect(try await Git.stashes(clean).map(\.id) == all.map(\.id))
        let original = try #require(try await Git.branches(clean).first { $0.name == api.branch })
        async let appLog = Git.history(app, filter: HistoryFilter(path: "Export.swift"))
        try await Git.switchBranch(clean, to: .local(original))
        let restored = await Git.status(api.root)
        try await Git.applyStash(restored, saved)
        try await Git.applyStash(await Git.status(api.root), all[0])
        #expect(try String(contentsOf: loose, encoding: .utf8) == "unsaved")
        #expect(try await Git.stashes(restored).count == 2)
        let log = try await appLog
        let appCommit = try #require(log.commits.first)
        await #expect(throws: UserError.self) { try await Git.files(appCommit, from: original.tip) }
        await #expect(throws: UserError.self) { try await Git.applyStash(app, saved) }
        await #expect(throws: UserError.self) { try await Git.switchBranch(app, to: .create("wrong", from: original.tip)) }
        try await Git.dropStash(restored, all[1])
        #expect(try await Git.stashes(restored).map(\.id) == [all[0].id])
        await #expect(throws: UserError.self) { try await Git.applyStash(restored, saved) }
        #expect(await Git.status(app.root) == app)
        #expect(try await Git.prepareCommit(app).entries == before.entries)
        #expect(await Git.status(docs.root) == docs)
    }
}

@Test @MainActor func gitHistoryIndependentPagesAndClosedBrowser() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    var repos = try await makeNoteKit(root)
    let app = repos[0], api = repos[1]
    for i in 1...60 { _ = try await Git.run(api.root, ["commit", "--allow-empty", "-m", "提交 \(i)"]) }
    repos[1] = await Git.status(api.root)
    repos[2].failure = "目录不可用"
    let git = GitPanelModel()
    git.repositories = repos
    git.choose(app)
    git.selectedRepos = [app.id, api.id]
    git.openBrowser(.history)
    let browser = try #require(git.browser)
    await browser.loadHistory(repos, append: false)
    #expect(browser.commits.count == 61)
    #expect(browser.failures == [repos[2].id: "目录不可用"])
    #expect(browser.more == [api.id])
    let current = browser.selectedID
    await browser.loadHistory(repos, append: true)
    #expect(browser.commits.count == 63)
    #expect(Set(browser.commits.map(\.id)).count == 63)
    #expect(browser.selectedID == current && browser.more.isEmpty)
    #expect(zip(browser.commits, browser.commits.dropFirst()).allSatisfy { $0.date >= $1.date })
    let pending = Task { await browser.loadHistory(repos, append: false) }
    await Task.yield()
    pending.cancel()
    browser.showHistory(app.id)
    browser.filter.path = "Export.swift"
    await browser.loadHistory([app], append: false)
    await pending.value
    #expect(browser.commits.map(\.repo.id) == [app.id])
    #expect(browser.failures.isEmpty)
    git.setVisible(false)
    #expect(git.browser == nil && git.selectedRepos == [app.id, api.id])
    browser.switchTo(.create("closed", from: nil), repo: app, git: git)
    #expect(!git.busy && git.activeRepo?.id == app.id)
    #expect(await Git.status(app.root) == app)
}

@Test func gitStashLiteralFilesAndNestedRepositories() async throws {
    try await repository { root in
        _ = try await Git.run(root, ["commit", "--allow-empty", "-m", "base"])
        let exclude = root.appendingPathComponent(".git/info/exclude")
        try FileManager.default.createDirectory(at: exclude.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "ignored\n".write(to: exclude, atomically: true, encoding: .utf8)
        let names = ["ignored", ":(glob)*", "-name\n含空格 的文件"]
        for name in names {
            try name.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let before = await Git.status(root)
        try await Git.stash(before, message: "特殊路径", includeUntracked: true)
        let empty = await Git.status(root)
        #expect(!empty.dirty)
        #expect(try String(contentsOf: root.appendingPathComponent("ignored"), encoding: .utf8) == "ignored")
        let item = try #require(try await Git.stashes(empty).first)
        try await Git.applyStash(empty, item)
        for name in names {
            #expect(try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8) == name)
        }
        let child = root.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        try await initializeGitFixture(child)
        let current = await Git.status(root)
        await #expect(throws: UserError.self) { try await Git.stash(current, message: "nested", includeUntracked: true) }
        #expect(await Git.status(root) == current)
        #expect(try await Git.stashes(current).count == 1)
    }
}

@Test @MainActor func taskLinksUseOriginalWorktreesAndCommitIDs() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: base) }
    let store = try Storage(directory: base)
    let project = Project(directory: base)
    try store.save(project)
    let space = try Space(project: project, store: store)
    for name in ["甲/app", "乙/app"] {
        let root = base.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try await initializeGitFixture(root)
        _ = try await Git.run(root, ["commit", "--allow-empty", "-m", name])
        _ = try await Git.run(root, ["branch", "work"])
        space.git.repositories.append(await Git.status(root))
    }
    let first = space.git.repositories[0], second = space.git.repositories[1]
    let a = TaskGitLink(first, reference: "refs/heads/work")
    let b = TaskGitLink(second, reference: "refs/heads/work")
    let commit = TaskGitLink(first, reference: first.head)
    #expect(a.id != b.id && a.resolve([second]) == nil)
    space.begin(.todo)
    let editor = try #require(space.editor)
    editor.binding(\.title).wrappedValue = "关联两处改动"
    for link in [a, b, commit] { editor.toggleLink(link) }
    try #require(space.closeEditor(complete: true))
    let saved = try #require(store.entries(in: space.id).first)
    #expect(saved.gitLinks == [a, b, commit])
    #expect(saved.state == .todo)
    #expect(try await a.history(in: first).branch == "refs/heads/work")
    #expect(try await commit.history(in: first).hash == first.head)
    do {
        _ = try await commit.history(in: second)
        Issue.record("允许了错误的仓库")
    } catch is UserError {}
    _ = try await Git.run(first.root, ["branch", "-d", "work"])
    do {
        _ = try await a.history(in: first)
        Issue.record("分支已删除")
    } catch is UserError {}
    #expect(try await b.history(in: second).branch == b.reference)
    space.edit(saved)
    space.editor?.toggleLink(a)
    #expect(space.closeEditor())
    #expect(try store.entries(in: space.id).first?.gitLinks == [b, commit])
    let export = NotebookExport(project: "项目", entries: [saved])
    let json = String(decoding: try export.data(json: true), as: UTF8.self)
    #expect(!json.contains("worktreeID") && !json.contains(base.path))
    #expect(String(decoding: try export.data(json: false), as: UTF8.self).contains(commit.reference))
    #expect(await Git.status(first.root).head == first.head)
    #expect(await Git.status(second.root).branch == second.branch)
}
