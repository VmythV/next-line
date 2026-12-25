import Foundation

struct WorktreeRow: Identifiable, Equatable, Sendable {
    let root: URL
    let main: Bool
    var head = ""
    var branch = ""
    var locked = false
    var missing = false
    var id: String { root.path }
    var title: String { branch.isEmpty ? "分离 · " + head.prefix(8) : branch }

    static func parse(_ data: Data) throws -> [Self] {
        let invalid = UserError("工作树清单不完整，请刷新后再试。")
        var rows = [Self]()
        var current: Self?
        for field in data.split(separator: 0, omittingEmptySubsequences: false) {
            guard let line = String(data: field, encoding: .utf8) else { throw invalid }
            if line.isEmpty {
                if let current { rows.append(current) }
                current = nil
            } else if line.hasPrefix("worktree /") {
                guard current == nil else { throw invalid }
                let path = String(line.dropFirst(9))
                current = Self(root: URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL, main: rows.isEmpty)
            } else {
                guard current != nil else { throw invalid }
                if line.hasPrefix("HEAD ") { current?.head = String(line.dropFirst(5)) }
                if line.hasPrefix("branch refs/heads/") { current?.branch = String(line.dropFirst(18)) }
                if line == "locked" || line.hasPrefix("locked ") { current?.locked = true }
                if line == "prunable" || line.hasPrefix("prunable ") { current?.missing = true }
            }
        }
        guard data.suffix(2) == Data([0, 0]), !rows.isEmpty, Set(rows.map(\.id)).count == rows.count else { throw invalid }
        return rows
    }
}

extension Git {
    static func worktrees(_ repo: Repository) async throws -> [WorktreeRow] {
        try WorktreeRow.parse(await run(repo.root, ["worktree", "list", "--porcelain", "-z"]))
    }

    static func addWorktree(_ repo: Repository, to root: URL, branch: String, existing: GitBranch?) async throws -> Repository {
        guard let tree = repo.worktree, root.isFileURL, root.path == root.standardizedFileURL.resolvingSymlinksInPath().path,
              !root.path.contains(where: \.isNewline), !root.pathComponents.contains(where: { $0.lowercased() == ".git" }),
              !root.inside(tree.gitDirectory), !root.inside(tree.commonDirectory),
              Project.accessible(root.deletingLastPathComponent().path),
              (try? FileManager.default.attributesOfItem(atPath: root.path)) == nil else {
            throw UserError("请选择可用的父目录和不存在的新文件夹。")
        }
        try await validateBranch(branch, in: repo)
        _ = try await editable(repo)
        let expected = existing?.tip.oid ?? repo.head
        guard [40, 64].contains(expected.count), expected.allSatisfy(\.isHexDigit) else {
            throw UserError("请先在原工作树创建首次提交。")
        }
        var args = ["worktree", "add"]
        if let existing {
            guard existing.tip.belongs(to: repo), existing.ref == "refs/heads/" + branch,
                  try await branches(repo).contains(where: {
                      $0.ref == existing.ref && $0.tip.oid == expected && !$0.current && $0.occupiedPath.isEmpty
                  }) else { throw UserError("分支已变化或正在使用，请刷新后重新选择。") }
            args += ["--", root.path, branch]
        } else {
            args += ["--no-track", "-b", branch, "--", root.path, expected]
        }
        _ = try await run(repo.root, args)
        let created = await status(root)
        guard created.worktree?.commonDirectory == tree.commonDirectory, created.branch == branch, created.head == expected else {
            throw UserError("工作树结果与预览不一致，请核对分支和目标目录。")
        }
        return created
    }

    static func removeWorktree(_ repo: Repository, row: WorktreeRow) async throws {
        guard !row.main, !row.locked, !row.missing, row.id != repo.id, !row.branch.isEmpty,
              row.root.standardizedFileURL.resolvingSymlinksInPath().path == row.id,
              let tree = repo.worktree, !tree.commonDirectory.inside(row.root),
              try await worktrees(repo).contains(row) else {
            throw UserError("不能移除主工作树、当前工作树、已锁定、已变化或分离的工作树。")
        }
        _ = try await checked(repo)
        let other = await status(row.root)
        guard let target = other.worktree, target.commonDirectory == tree.commonDirectory,
              target.gitDirectory != tree.gitDirectory, target.gitDirectory != tree.commonDirectory,
              other.head == row.head, other.branch == row.branch, !other.dirty else {
            throw UserError("工作树已有变化或存在本地文件，请先检查。")
        }
        _ = try await editable(other)
        let flags = try await run(row.root, ["ls-files", "-v", "-z"])
        guard flags.split(separator: 0).allSatisfy({ $0.first == UInt8(ascii: "H") }) else {
            throw UserError("工作树含跳过检查的文件，请在终端核对后处理。")
        }
        let changes = try await run(row.root, ["-c", "core.fsmonitor=false", "status", "--porcelain=v2", "-z",
                                                "--ignored=matching", "--untracked-files=all", "--ignore-submodules=none"])
        guard changes.isEmpty else { throw UserError("发现未提交、未跟踪或被忽略的文件，请先移出或保存。") }
        _ = try await run(repo.root, ["worktree", "remove", "--", row.id])
        guard try await !worktrees(repo).contains(where: { $0.id == row.id }) else {
            throw UserError("仍能找到工作树，请检查原目录。")
        }
    }
}
