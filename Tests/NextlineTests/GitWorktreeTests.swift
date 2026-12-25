import Foundation
import Testing
@testable import Nextline

@Test func worktreeListingHandlesLockedAndUnusualPaths() throws {
    let listing = "worktree /仓库 one\0HEAD abc\0branch refs/heads/main\0\0worktree /另\n一个\0HEAD def\0detached\0locked 维护\n中\0\0"
    let rows = try WorktreeRow.parse(Data(listing.utf8))
    try #require(rows.count == 2)
    #expect(rows[0].main && rows[0].branch == "main")
    #expect(rows[1].locked && !rows[1].main && rows[1].id == "/另\n一个")
    #expect(throws: UserError.self) { try WorktreeRow.parse(Data(listing.utf8.dropLast())) }
}

@Test func addAndRemoveWorktreesKeepsBothBranches() async throws {
    try await repository { root in
        try "首行\n".write(to: root.appendingPathComponent("内容"), atomically: true, encoding: .utf8)
        _ = try await Git.run(root, ["add", "内容"])
        _ = try await Git.run(root, ["commit", "-m", "第一次提交"])
        let repo = await Git.status(root)
        let path = root.appendingPathComponent(".trees").appendingPathComponent("功能 分支")
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: false)
        let created = try await Git.addWorktree(repo, to: path, branch: "feature/导出", existing: nil)
        let trees = try await Git.worktrees(repo)
        let row = try #require(trees.first { $0.id == path.path })
        #expect(row.branch == "feature/导出" && row.head == repo.head)
        #expect(created.worktree != repo.worktree && created.worktree?.commonDirectory == repo.worktree?.commonDirectory)
        #expect(try String(contentsOf: path.appendingPathComponent("内容"), encoding: .utf8) == "首行\n")
        await #expect(throws: UserError.self) { try await Git.removeWorktree(created, row: row) }
        let main = try #require(trees.first { $0.main })
        await #expect(throws: UserError.self) { try await Git.removeWorktree(created, row: main) }
        await #expect(throws: UserError.self) { try await Git.addWorktree(repo, to: path, branch: "must-not-exist", existing: nil) }
        try await Git.removeWorktree(repo, row: row)
        #expect(!FileManager.default.fileExists(atPath: path.path))
        let branches = try await Git.branches(repo)
        #expect(branches.count == 2)
        let original = try #require(branches.first { $0.name == row.branch })
        let again = try await Git.addWorktree(repo, to: path, branch: row.branch, existing: original)
        #expect(again.branch == row.branch && again.head == repo.head)
        #expect(await Git.status(root).branch == "main")
    }
}

@Test func removingWorktreeRejectsChangedIgnoredAndHiddenFiles() async throws {
    try await repository { root in
        try "*.local\n".write(to: root.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        _ = try await Git.run(root, ["add", ".gitignore"])
        _ = try await Git.run(root, ["commit", "-m", "base"])
        let repo = await Git.status(root)
        let target = root.appendingPathComponent("副本")
        _ = try await Git.addWorktree(repo, to: target, branch: "local", existing: nil)
        let row = try #require(try await Git.worktrees(repo).last)
        let fm = FileManager.default
        for name in ["密钥.local", ".未跟踪"] {
            let file = target.appendingPathComponent(name)
            try "保留".write(to: file, atomically: true, encoding: .utf8)
            await #expect(throws: UserError.self) { try await Git.removeWorktree(repo, row: row) }
            #expect(try String(contentsOf: file, encoding: .utf8) == "保留")
            try fm.removeItem(at: file)
        }
        _ = try await Git.run(root, ["worktree", "lock", "--reason", "使用中", target.path])
        await #expect(throws: UserError.self) { try await Git.removeWorktree(repo, row: row) }
        _ = try await Git.run(root, ["worktree", "unlock", target.path])
        _ = try await Git.run(target, ["update-index", "--assume-unchanged", ".gitignore"])
        await #expect(throws: UserError.self) { try await Git.removeWorktree(repo, row: row) }
        _ = try await Git.run(target, ["update-index", "--no-assume-unchanged", ".gitignore"])
        _ = try await Git.run(target, ["commit", "--allow-empty", "-m", "changed"])
        await #expect(throws: UserError.self) { try await Git.removeWorktree(repo, row: row) }
        #expect(fm.fileExists(atPath: target.path))
    }
}
