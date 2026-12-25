import Foundation
import Testing
@testable import Nextline

@Test func gitSubmoduleIsAReferenceAndNeverInitialized() async throws {
    try await repository { root in
        let child = root.appendingPathComponent("child")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        try await initializeGitFixture(child)
        let code = child.appendingPathComponent("file")
        try "first".write(to: code, atomically: true, encoding: .utf8)
        _ = try await Git.run(child, ["add", "file"])
        _ = try await Git.run(child, ["commit", "-m", "first"])
        let first = await Git.status(child)
        let modules = "[submodule \"child\"]\n\tpath = child\n\turl = ../child\n[submodule \"absent\"]\n\tpath = absent\n\turl = ../absent\n"
        try modules.write(to: root.appendingPathComponent(".gitmodules"), atomically: true, encoding: .utf8)
        _ = try await Git.run(root, ["add", "--", ".gitmodules", "child"])
        _ = try await Git.run(root, ["update-index", "--add", "--cacheinfo", "160000," + first.head + ",absent"])
        try FileManager.default.createDirectory(at: root.appendingPathComponent("absent"), withIntermediateDirectories: false)
        _ = try await Git.run(root, ["commit", "-m", "parent"])
        try "next".write(to: code, atomically: true, encoding: .utf8)
        let parent = await Git.status(root)
        #expect(parent.uninitializedModules == ["absent"])
        #expect(parent.changes.map(\.path) == ["child"])
        let dirty = try #require(parent.changes.first)
        #expect(!dirty.canStage && !dirty.canDiscard)
        await #expect(throws: UserError.self) { try await Git.changeFiles(parent, changes: [dirty], unstage: false) }
        _ = try await Git.run(child, ["commit", "-am", "new commit"])
        let moved = await Git.status(root)
        let ref = try #require(moved.changes.first)
        #expect(ref.canStage && ref.submodule.hasPrefix("SC"))
        try await Git.changeFiles(moved, changes: [ref], unstage: false)
        #expect(await Git.status(root).stagedChanges.map(\.path) == ["child"])
        #expect(await Git.status(child).changes.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("absent").path).isEmpty)
    }
}

@Test @MainActor func gitSmallRefreshDoesNotWaitForBusyRepository() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    let git = GitPanelModel()
    defer { git.pause(); try? FileManager.default.removeItem(at: root) }
    let slow = root.appendingPathComponent("large")
    let fast = root.appendingPathComponent("small")
    for url in [slow, fast] {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try await initializeGitFixture(url)
    }
    let file = slow.appendingPathComponent("file")
    try "file filter=test\n".write(to: slow.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
    try "stage".write(to: file, atomically: true, encoding: .utf8)
    _ = try await Git.run(slow, ["add", "-A"])
    _ = try await Git.run(slow, ["commit", "-m", "slow"])
    let marker = root.appendingPathComponent("reading")
    _ = try await Git.run(slow, ["config", "filter.test.clean", "touch ../reading; sleep 2; cat"])
    try "other".write(to: file, atomically: true, encoding: .utf8)
    let smallFile = fast.appendingPathComponent("file.txt")
    try "first".write(to: smallFile, atomically: true, encoding: .utf8)
    git.start(Project(directory: root))
    git.setVisible(true)
    try await waitForCondition {
        FileManager.default.fileExists(atPath: marker.path) && git.repositories.contains { $0.id == fast.path && $0.dirty }
    }
    let small = try #require(git.repositories.first { $0.id == fast.path })
    git.show(small, try #require(small.changes.first), staged: false)
    try await waitForCondition { git.preview.contains("+first") }
    try "second".write(to: smallFile, atomically: true, encoding: .utf8)
    try await waitForCondition { git.preview.contains("+second") }
    #expect(git.repositories.first { $0.id == slow.path }?.worktree == nil)
    try await waitForCondition { git.repositories.first { $0.id == slow.path }?.dirty == true }
}

@Test func gitDiscardOnlyReviewedWorktreeFile() async throws {
    try await repository { root in
        let path = "-[a] 中文\n节.swift"
        let file = root.appendingPathComponent(path)
        let other = root.appendingPathComponent("other")
        try "base\n".write(to: file, atomically: true, encoding: .utf8)
        _ = try await Git.run(root, ["add", "--", path])
        _ = try await Git.run(root, ["commit", "-m", "base"])
        try "staged\n".write(to: file, atomically: true, encoding: .utf8)
        _ = try await Git.run(root, ["add", "--", path])
        try "loose\n".write(to: other, atomically: true, encoding: .utf8)
        try "uncommitted\n".write(to: file, atomically: true, encoding: .utf8)
        let repo = await Git.status(root)
        let current = try #require(repo.changes.first { $0.path == path })
        let loose = try #require(repo.changes.first { $0.path == "other" })
        let preview = GitDiff(try await Git.diff(repo, change: current, staged: false))
        #expect(current.canDiscard && !loose.canDiscard)
        let index = try await Git.entries(repo)
        try "updated\n".write(to: file, atomically: true, encoding: .utf8)
        await #expect(throws: UserError.self) { try await Git.discard(repo, change: current, preview: preview) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "updated\n")
        let new = GitDiff(try await Git.diff(repo, change: current, staged: false))
        await #expect(throws: UserError.self) { try await Git.discard(repo, change: loose, preview: new) }
        try await Git.discard(repo, change: current, preview: new)
        #expect(try String(contentsOf: file, encoding: .utf8) == "staged\n")
        #expect(try await Git.entries(repo) == index)
        try FileManager.default.removeItem(at: file)
        let deleted = await Git.status(root)
        let missing = try #require(deleted.changes.first { $0.path == path })
        let deletion = GitDiff(try await Git.diff(deleted, change: missing, staged: false))
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let child = file.appendingPathComponent("child")
        try "private".write(to: child, atomically: true, encoding: .utf8)
        await #expect(throws: UserError.self) { try await Git.discard(deleted, change: missing, preview: deletion) }
        #expect(try String(contentsOf: child, encoding: .utf8) == "private")
        try FileManager.default.removeItem(at: file)
        try await Git.discard(deleted, change: missing, preview: deletion)
        #expect(try String(contentsOf: file, encoding: .utf8) == "staged\n")
        #expect(try String(contentsOf: other, encoding: .utf8) == "loose\n")
        #expect(try await Git.entries(repo) == index)
    }
}

@Test @MainActor func gitDeepLookupIgnoreAndRestoreDoNotTouchFiles() async throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: tmp) }
    let root = tmp.appendingPathComponent("project")
    let deep = root.appendingPathComponent("one/two/three/four/repo")
    let outside = tmp.appendingPathComponent("other/repo")
    for url in [deep, outside] {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try await initializeGitFixture(url)
    }
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("alias"), withDestinationURL: outside)
    let project = Project(directory: root)
    #expect(Git.discover(project).isEmpty)
    #expect(Git.discover(project, inside: root.appendingPathComponent("one")).map(\.path) == [deep.path])
    #expect(Git.discover(project, inside: root.appendingPathComponent("alias")).isEmpty)
    let space = try Space(project: project, store: Storage(directory: tmp))
    defer { space.shutdown() }
    let old = await Git.status(deep)
    let new = await Git.status(outside)
    space.project.gitDrafts[old.draftKey] = "保留原仓库草稿"
    space.includeRepository(deep)
    #expect(Git.discover(space.project).map(\.path) == [old.id])
    space.ignoreRepository(old)
    #expect(Git.discover(space.project).isEmpty)
    space.includeRepository(deep)
    #expect(space.project.ignoredRepos.isEmpty)
    space.includeRepository(outside, replacing: old)
    #expect(Git.discover(space.project).map(\.path) == [new.id])
    #expect(space.project.gitDrafts[new.draftKey] == nil)
    #expect(await Git.status(deep) == old)
    #expect(await Git.status(outside) == new)
}

@Test func gitWhitespacePreviewNeverBecomesAPatch() async throws {
    try await repository { root in
        let file = root.appendingPathComponent("spacing.txt")
        let original = "let x = 1\n" + String(repeating: "line\n", count: 10) + "before\n"
        try original.write(to: file, atomically: true, encoding: .utf8)
        _ = try await Git.run(root, ["add", "spacing.txt"])
        _ = try await Git.run(root, ["commit", "-m", "base"])
        let revised = original.replacingOccurrences(of: "x = 1", with: "x=1").replacingOccurrences(of: "before", with: "after\nadded")
        try revised.write(to: file, atomically: true, encoding: .utf8)
        let repo = await Git.status(root)
        let change = try #require(repo.changes.first)
        let full = GitDiff(try await Git.diff(repo, change: change, staged: false), change: change)
        let filtered = try await Git.diff(repo, change: change, staged: false, ignoreWhitespace: true)
        let preview = GitDiff(filtered, change: change, ignoringWhitespace: true)
        #expect(full.headers.count == 2 && preview.headers.count == 1)
        #expect(preview.hunks.isEmpty && !preview.lines.contains("+let x=1"))
        let row = try #require(preview.headers.first)
        #expect(throws: UserError.self) { try preview.patch(at: row, reverse: false) }
        let pairs = full.pairedLines()
        let removed = try #require(full.lines.firstIndex(of: "-before"))
        let added = try #require(full.lines.firstIndex(of: "+added"))
        #expect(pairs.contains { $0.left == removed && $0.right == added - 1 })
        #expect(pairs.contains { $0.left == nil && $0.right == added })
        #expect(Set(pairs.map(\.id)).count == pairs.count)
        #expect(try await Git.text(root, ["show", ":spacing.txt"]) == original)
        #expect(try String(contentsOf: file, encoding: .utf8) == revised)
    }
}

@Test @MainActor func gitListingSeparatesBrowsingAndCheckedScope() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: root) }
    let repos = try await makeNoteKit(root)
    let app = repos[0], api = repos[1], docs = repos[2]
    var project = Project(directory: root)
    project.gitAliases = [api.id: "服务接口"]
    let git = GitPanelModel()
    git.repositories = repos
    git.selectedRepos = [app.id, docs.id]
    let all = git.listing(in: project)
    #expect(all.map(\.id) == repos.map(\.id))
    #expect(all[0].rows.map(\.staged) == [true, false])
    #expect(Set(all.flatMap(\.rows).map(\.id)).count == 5)
    #expect(git.step(1, in: project) && git.staged)
    #expect(git.step(1, in: project) && !git.staged)
    #expect(git.step(1, in: project) && git.activeRepo?.id == api.id)
    #expect(git.step(-1, in: project) && git.activeRepo?.id == app.id)
    git.view.query = "接口"
    #expect(git.listing(in: project).map(\.id) == [api.id])
    git.view.query = "exporttests"
    #expect(git.listing(in: project).flatMap(\.files).map(\.path) == ["ExportTests.swift"])
    git.view.query = ""
    git.view.filter = .outgoing
    #expect(git.listing(in: project).map(\.id) == [api.id])
    git.view.filter = .conflict
    #expect(git.listing(in: project).isEmpty && !git.step(1, in: project))
    var conflict = docs
    conflict.changes = [Change(path: "README.md", xy: "UU")]
    git.update(conflict)
    #expect(git.listing(in: project).map(\.id) == [docs.id])
    git.clearFilters()
    #expect(git.listing(in: project).first?.id == docs.id)
    git.view.scope = api.id
    #expect(git.listing(in: project).map(\.id) == [api.id])
    #expect(git.targets.map(\.id) == [app.id, docs.id])
    git.pause()
}
