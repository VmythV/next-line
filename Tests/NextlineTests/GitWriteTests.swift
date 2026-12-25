import Foundation
import Testing
@testable import Nextline

func repository(_ body: (URL) async throws -> Void) async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("Nextline Git \(UUID().uuidString)").resolvingSymlinksInPath()
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    try await initializeGitFixture(root)
    try await body(root)
}

func initializeGitFixture(_ root: URL) async throws {
    _ = try await Git.run(root, ["init", "--template=", "-b", "main"])
    for (name, value) in [("user.name", "Nextline Test"), ("user.email", "test@example.invalid"),
                          ("core.hooksPath", ".git/hooks"), ("commit.gpgSign", "false"), ("core.autocrlf", "false")] {
        _ = try await Git.run(root, ["config", "--local", name, value])
    }
}

func hook(_ script: String, at root: URL, name: String = "pre-commit") throws {
    let folder = root.appendingPathComponent(".git/hooks")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent(name)
    try ("#!/bin/sh\nset -e\n" + script + "\n").write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
}

@Test @MainActor func gitPipesAreNotInheritedByNewShells() throws {
    let pipe = try Git.processPipe()
    for handle in [pipe.fileHandleForReading, pipe.fileHandleForWriting] {
        let flags = fcntl(handle.fileDescriptor, F_GETFD)
        #expect(flags >= 0 && flags & FD_CLOEXEC != 0)
    }
}

@Test func gitWholeFilesAndFirstCommit() async throws {
    try await repository { root in
        let names = ["--中文\n*.md", ":[a] 文本", "leave.md"]
        for name in names { try Data([0, 1, 2, 3]).write(to: root.appendingPathComponent(name)) }
        let repo = await Git.status(root)
        let selected = repo.changes.filter { $0.path != names.last }
        try #require(selected.count == 2)
        try await Git.changeFiles(repo, changes: selected, unstage: false)
        let staged = await Git.status(root)
        #expect(staged.stagedChanges.count == 2)
        let file = try #require(staged.stagedChanges.first)
        let data = try await Git.diff(staged, change: file, staged: true)
        #expect(GitDiff(data, change: file, staged: true).hunks.isEmpty)
        try await Git.changeFiles(staged, changes: [file], unstage: true)
        #expect(try Data(contentsOf: root.appendingPathComponent(file.path)) == Data([0, 1, 2, 3]))
        let review = try await Git.prepareCommit(staged)
        try #require(review.repo.stagedChanges.count == 1)
        await #expect(throws: UserError.self) { try await Git.commit(review, message: " \n") }
        let message = "初次提交\n\n保留 $(echo test) 和 '引号'"
        let result = try await Git.commit(review, message: message)
        #expect(result.verified)
        #expect(result.id == (try await Git.text(root, ["rev-parse", "HEAD"])).trimmed)
        #expect(try await Git.text(root, ["log", "-1", "--format=%B"]).trimmed == message)
        #expect(await Git.status(root).changes.filter(\.untracked).count == 2)
        await #expect(throws: UserError.self) { try await Git.commit(review, message: message) }
    }
}

@Test func gitHunksPreserveOtherChanges() async throws {
    try await repository { root in
        let name = "中文 项目.txt"
        let path = root.appendingPathComponent(name)
        let base = (1...45).map { "line \($0)" }.joined(separator: "\r\n")
        let first = base.replacingOccurrences(of: "line 2\r", with: "A1\r\nA2\r\nA3\r")
        let both = first.replacingOccurrences(of: "line 45", with: "尾行")
        try base.write(to: path, atomically: true, encoding: .utf8)
        _ = try await Git.run(root, ["add", "--", name])
        _ = try await Git.run(root, ["commit", "-m", "base"])
        try both.write(to: path, atomically: true, encoding: .utf8)
        func hunk(_ unstage: Bool, count: Int) async throws {
            let repo = await Git.status(root)
            let change = try #require(repo.changes.first)
            let data = try await Git.diff(repo, change: change, staged: unstage)
            let diff = GitDiff(data, change: change, staged: unstage)
            try #require(diff.hunks.count == count)
            let line = try #require(diff.hunks.last)
            try await Git.changeHunk(repo, change: change, unstage: unstage, preview: diff, line: line)
        }
        try await hunk(false, count: 2)
        #expect(try await Git.text(root, ["show", ":" + name]) == base.replacingOccurrences(of: "line 45", with: "尾行"))
        try await hunk(true, count: 1)
        #expect(await Git.status(root).stagedChanges.isEmpty)
        #expect(try String(contentsOf: path, encoding: .utf8) == both)
        try await hunk(false, count: 2)
        try await hunk(false, count: 1)
        try await hunk(true, count: 2)
        let review = try await Git.prepareCommit(await Git.status(root))
        _ = try await Git.commit(review, message: "only the first hunk")
        #expect(try await Git.text(root, ["show", "HEAD:" + name]) == first)
        #expect(try String(contentsOf: path, encoding: .utf8) == both)
        #expect(await Git.status(root).changes.first?.xy == ".M")
    }
}

@Test func gitStaleDiffAndReviewRefuseWrites() async throws {
    try await repository { root in
        let path = root.appendingPathComponent("a")
        try "1\n".write(to: path, atomically: true, encoding: .utf8)
        _ = try await Git.run(root, ["add", "a"])
        _ = try await Git.run(root, ["commit", "-m", "base"])
        try "2\n".write(to: path, atomically: true, encoding: .utf8)
        let repo = await Git.status(root)
        let change = try #require(repo.changes.first)
        let diff = GitDiff(try await Git.diff(repo, change: change, staged: false), change: change, staged: false)
        let line = try #require(diff.hunks.first)
        try "3\n".write(to: path, atomically: true, encoding: .utf8)
        await #expect(throws: UserError.self) {
            try await Git.changeHunk(repo, change: change, unstage: false, preview: diff, line: line)
        }
        #expect(await Git.status(root).stagedChanges.isEmpty)
        try await Git.changeFiles(repo, changes: [change], unstage: false)
        let review = try await Git.prepareCommit(repo)
        try "4\n".write(to: path, atomically: true, encoding: .utf8)
        _ = try await Git.run(root, ["add", "a"])
        await #expect(throws: UserError.self) { try await Git.commit(review, message: "stale") }
        let next = try await Git.prepareCommit(repo)
        _ = try await Git.run(root, ["switch", "-c", "other"])
        await #expect(throws: UserError.self) { try await Git.commit(next, message: "branch changed") }
        let other = await Git.status(root)
        #expect(other.head == repo.head)
        #expect(other.draftKey != repo.draftKey)
        let lock = root.appendingPathComponent(".git/index.lock")
        try Data("other process".utf8).write(to: lock)
        await #expect(throws: UserError.self) {
            try await Git.changeFiles(other, changes: other.stagedChanges, unstage: true)
        }
        #expect(try String(contentsOf: lock, encoding: .utf8) == "other process")
        #expect(try await Git.text(root, ["show", ":a"]) == "4\n")
    }
}

@Test func gitCommitIsolatedFromLateStagingAndHookFailure() async throws {
    try await repository { root in
        for name in ["a", "late"] {
            try name.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        _ = try await Git.run(root, ["add", "a"])
        let review = try await Git.prepareCommit(await Git.status(root))
        try hook("echo blocked >&2\nexit 1", at: root)
        await #expect(throws: UserError.self) { try await Git.commit(review, message: "blocked") }
        #expect(await Git.status(root).head == "(initial)")
        try hook("unset GIT_INDEX_FILE\n/usr/bin/git add -- late", at: root)
        let result = try await Git.commit(review, message: "isolated")
        #expect(result.verified)
        #expect(try await Git.text(root, ["ls-tree", "--name-only", "HEAD"]) == "a\n")
        #expect(await Git.status(root).stagedChanges.map(\.path) == ["late"])
        let next = try await Git.prepareCommit(await Git.status(root))
        try hook("echo modified > a\n/usr/bin/git add -- a", at: root)
        let modified = try await Git.commit(next, message: "index changed by hook")
        #expect(!modified.verified)
        #expect(try await Git.text(root, ["show", modified.id + ":a"]) == "modified\n")
        #expect(try await Git.text(root, ["show", ":a"]) == "a")
    }
}

@Test func gitRenameAndDirectoryReplacementKeepOtherFilesOut() async throws {
    try await repository { root in
        let a = root.appendingPathComponent("a")
        let b = root.appendingPathComponent("b")
        try "file".write(to: a, atomically: true, encoding: .utf8)
        _ = try await Git.run(root, ["add", "a"])
        _ = try await Git.run(root, ["commit", "-m", "base"])
        _ = try await Git.run(root, ["mv", "a", "b"])
        let moved = await Git.status(root)
        let rename = try #require(moved.stagedChanges.first)
        #expect(rename.original == "a")
        try await Git.changeFiles(moved, changes: [rename], unstage: true)
        #expect(await Git.status(root).stagedChanges.isEmpty)
        #expect(try String(contentsOf: b, encoding: .utf8) == "file")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: false)
        try "other".write(to: a.appendingPathComponent("other"), atomically: true, encoding: .utf8)
        let replaced = await Git.status(root)
        for change in replaced.changes where change.path != "b" {
            await #expect(throws: UserError.self) {
                try await Git.changeFiles(replaced, changes: [change], unstage: false)
            }
        }
        let unrelated = try #require(replaced.changes.first { $0.path == "b" })
        try await Git.changeFiles(replaced, changes: [unrelated], unstage: false)
        #expect(await Git.status(root).stagedChanges.map(\.path) == ["b"])
    }
}

@Test func gitLinkedWorktreeCommitLeavesMainIndexUntouched() async throws {
    try await repository { root in
        _ = try await Git.run(root, ["commit", "--allow-empty", "-m", "base"])
        let child = root.appendingPathComponent("linked")
        _ = try await Git.run(root, ["worktree", "add", "-b", "other", child.path])
        for folder in [root, child] {
            try folder.path.write(to: folder.appendingPathComponent("file"), atomically: true, encoding: .utf8)
            _ = try await Git.run(folder, ["add", "file"])
        }
        let main = try await Git.prepareCommit(await Git.status(root))
        let linked = try await Git.prepareCommit(await Git.status(child))
        #expect(main.repo.worktree?.commonDirectory == linked.repo.worktree?.commonDirectory)
        #expect(main.repo.draftKey != linked.repo.draftKey)
        _ = try await Git.commit(linked, message: "linked only")
        #expect(try await Git.text(child, ["show", "HEAD:file"]) == child.path)
        let after = try await Git.prepareCommit(main.repo)
        #expect(after.entries == main.entries)
        #expect(after.repo.head == main.repo.head)
    }
}

@Test func gitEmptyAndConflictedReviewsCannotCommit() async throws {
    try await repository { root in
        let empty = try await Git.prepareCommit(await Git.status(root))
        #expect(empty.blocker != nil)
        await #expect(throws: UserError.self) { try await Git.commit(empty, message: "empty") }
        _ = try await Git.run(root, ["commit", "--allow-empty", "-m", "base"])
        _ = try await Git.run(root, ["branch", "other"])
        for branch in ["other", "main"] {
            _ = try await Git.run(root, ["switch", branch])
            try branch.write(to: root.appendingPathComponent("both"), atomically: true, encoding: .utf8)
            _ = try await Git.run(root, ["add", "both"])
            _ = try await Git.run(root, ["commit", "-m", branch])
        }
        await #expect(throws: UserError.self) { try await Git.run(root, ["merge", "--no-edit", "other"]) }
        let merging = await Git.status(root)
        let conflict = try #require(merging.changes.first)
        #expect(conflict.conflict && !conflict.canStage)
        await #expect(throws: UserError.self) { try await Git.prepareCommit(merging) }
        #expect(await Git.status(root).head == merging.head)
    }
}
