import Foundation
import Observation
import Testing
@testable import Nextline

@Test func gitMissingExecutableCanBeRechecked() async throws {
    try await repository { root in
        let missing = await Git.$executable.withValue(root.appendingPathComponent("missing-git")) {
            await Git.status(root)
        }
        #expect(missing.failure?.contains("重新检测") == true)
        #expect(missing.worktree == nil)
        #expect(await Git.status(root).worktree != nil)
    }
}

@Test func gitPorcelainPathsAndConflicts() throws {
    let data = Data(("# branch.oid (initial)\0# branch.head main\0# branch.upstream origin/main\0# branch.ab +2 -1\0"
        + "1 MM N... 100644 100644 100644 a b 中文 文件\n2.txt\0"
        + "2 R. N... 100644 100644 100644 a b R100 new name\0old name\0"
        + "u UU N... 100644 100644 100644 100644 a b c file\0? notes.md\0").utf8)
    let repo = try Repository.parse(data, at: URL(fileURLWithPath: "/tmp"))
    #expect(repo.branch == "main")
    #expect(repo.trackingKnown && repo.ahead == 2 && repo.behind == 1)
    #expect(repo.changes.count == 4)
    #expect(repo.changes[0].staged && repo.changes[0].unstaged)
    #expect(repo.changes[0].path == "中文 文件\n2.txt")
    #expect(repo.changes[1].original == "old name")
    #expect(repo.changes[2].conflict)
    #expect(repo.changes[3].untracked)
}

@Test func gitUnknownUpstreamIsNotShownAsSynced() throws {
    let root = URL(fileURLWithPath: "/tmp")
    let data = Data("# branch.head main\0# branch.upstream origin/main\0# branch.ab +? -?\0".utf8)
    var repo = try Repository.parse(data, at: root)
    #expect(!repo.trackingKnown && repo.upstreamLabel == "未获取 · origin/main")
    repo.upstream = ""
    #expect(repo.upstreamLabel == "未设置上游")
    repo.head = "(initial)"
    #expect(repo.upstreamLabel == "尚无提交")
    repo.head = "abcde123"
    repo.branch = "(detached)"
    #expect(repo.upstreamLabel == "分离头指针")
}

@Test func localRepositoryDiscoveryAndDiff() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("nl-git-"+UUID().uuidString)
    let repo = root.appendingPathComponent("应用 1")
    let nested = root.appendingPathComponent("server/api")
    let ignored = root.appendingPathComponent("node_modules/ignore")
    defer { try? fm.removeItem(at: root) }
    for directory in [repo, nested, ignored] {
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        _ = try await Git.run(directory, ["init", "-b", "main"])
    }
    let alias = root.appendingPathComponent("alias")
    try fm.createSymbolicLink(at: alias, withDestinationURL: repo)
    var project = Project(directory: root)
    project.includedRepos = [alias.path]
    let paths = Git.discover(project)
    #expect(paths.count == 2)
    project.ignoredRepos = [repo.resolvingSymlinksInPath().path]
    #expect(Git.discover(project).count == 1)
    #expect(Git.discover(Project(directory: root, home: true)).isEmpty)
    let name = "中文 示例.txt"
    let path = repo.appendingPathComponent(name)
    try "first\n".write(to: path, atomically: true, encoding: .utf8)
    _ = try await Git.run(repo, ["add", "--", name])
    try "second\n".write(to: path, atomically: true, encoding: .utf8)
    let actual = await Git.status(repo)
    #expect(actual.failure == nil)
    let change = try #require(actual.changes.first)
    #expect(change.staged && change.unstaged)
    let diff = try await Git.diff(actual, change: change, staged: false)
    #expect(String(decoding: diff, as: UTF8.self).contains("+second"))
    let index = try await Git.diff(actual, change: change, staged: true)
    #expect(String(decoding: index, as: UTF8.self).contains("+first"))
    #expect(try String(contentsOf: path, encoding: .utf8) == "second\n")
    let unusual = "  中文\n[1] *.md"
    try "unrelated\n".write(to: repo.appendingPathComponent(unusual), atomically: true, encoding: .utf8)
    _ = try await Git.run(repo, ["add", "--", unusual])
    let change2 = try #require(await Git.status(repo).changes.first { $0.path == unusual })
    let diff2 = try await Git.diff(actual, change: change2, staged: true)
    #expect(String(decoding: diff2, as: UTF8.self).contains("+unrelated"))
    #expect(!String(decoding: diff2, as: UTF8.self).contains("+first"))
}

@Test @MainActor func gitUnchangedStatusPreservesCachedListing() {
    let model = GitPanelModel()
    let repo = Repository(root: FileManager.default.temporaryDirectory, changes: [Change(path: "note.md", xy: ".M")])
    model.repositories = [repo]
    withObservationTracking {
        _ = model.repositories
        _ = model.view
    } onChange: {
        Issue.record("仓库和选择未变化时不应重建列表")
    }
    model.update(repo)
}

@Test @MainActor func externalGitDirectoryRefreshesOnlyVisibleDiff() async throws {
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    let root = folder.appendingPathComponent("workspace")
    let child = root.appendingPathComponent("app")
    let metadata = folder.appendingPathComponent("metadata")
    let model = GitPanelModel()
    defer { model.pause(); try? fm.removeItem(at: folder) }
    try fm.createDirectory(at: child, withIntermediateDirectories: true)
    _ = try await Git.run(root, ["init", "-b", "main"])
    _ = try await Git.run(child, ["init", "-b", "main", "--separate-git-dir", metadata.path])
    let path = child.appendingPathComponent("note.md")
    try "first".write(to: path, atomically: true, encoding: .utf8)
    model.start(Project(directory: root))
    model.setVisible(true)
    func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<120 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(40))
        }
        try #require(condition())
    }
    try await waitFor { model.locate(child)?.changes.first?.untracked == true }
    let repo = try #require(model.locate(child))
    #expect(repo.externalGitDirectories == [metadata.resolvingSymlinksInPath().path])
    #expect(model.locate(root)?.id == root.resolvingSymlinksInPath().path)
    let file = try #require(repo.changes.first)
    model.show(repo, file, staged: false)
    try await waitFor { model.preview == "+first" }
    _ = try await Git.run(child, ["add", "--", "note.md"])
    try await waitFor { model.staged && model.selectedChange?.staged == true }
    model.setVisible(false)
    try "next".write(to: path, atomically: true, encoding: .utf8)
    try await waitFor { model.selectedChange?.unstaged == true }
    #expect(model.preview.isEmpty)
    model.setVisible(true)
    try await waitFor { model.preview.contains("+first") }
    let updated = try #require(model.selectedChange)
    model.show(repo, updated, staged: false)
    try await waitFor { model.preview.contains("+next") }
    model.start(Project(directory: child))
    try await waitFor { !model.scanning && model.repositories.count == 1 }
    #expect(model.activeRepo?.id == repo.id)
}
