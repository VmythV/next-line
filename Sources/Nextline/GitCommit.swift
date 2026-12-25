import Foundation

struct CommitReview: Identifiable, Sendable {
    let id = UUID()
    let repo: Repository
    let entries: Data

    var blocker: String? {
        if repo.changes.contains(where: \.conflict) { return "请先解决仓库中的冲突。" }
        if repo.stagedChanges.isEmpty { return "请先暂存需要提交的改动。" }
        return nil
    }
}

struct CommitResult: Identifiable, Sendable {
    let repo: Repository
    let id: String
    let verified: Bool
    var shortID: String { String(id.prefix(8)) }
}

extension Git {
    static func entries(_ repo: Repository, index: URL? = nil) async throws -> Data {
        try await run(repo.root, ["ls-files", "--stage", "-z"], index: index)
    }

    static func checkOperation(_ repo: Repository, allowingMerge: Bool = false, allowingRebase: Bool = false) throws {
        guard let tree = repo.worktree else { throw UserError("请刷新仓库后重试。") }
        let markers = ["CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-apply", "sequencer"] + (allowingRebase ? [] : ["rebase-merge"])
        if markers.contains(where: { FileManager.default.fileExists(atPath: tree.gitDirectory.appendingPathComponent($0).path) }) {
            throw UserError("仓库有未完成的 Git 操作，请先在终端中处理。")
        }
        if !allowingMerge, FileManager.default.fileExists(atPath: tree.gitDirectory.appendingPathComponent("MERGE_HEAD").path) {
            throw UserError("此工作树正在合并，请先在「拉取与合并」中处理。")
        }
    }

    static func prepareCommit(_ repo: Repository) async throws -> CommitReview {
        let before = try await entries(repo)
        let current = try await checked(repo)
        try checkOperation(current)
        guard try await entries(current) == before else {
            throw UserError("读取预览时暂存区发生变化，请重新打开预览。")
        }
        return CommitReview(repo: current, entries: before)
    }

    private static let changed = UserError("暂存区已有变化，未提交。请重新预览全部已暂存文件。")

    static func validateCommit(_ review: CommitReview, message: String) async throws {
        if let blocker = review.blocker { throw UserError(blocker) }
        guard !message.trimmed.isEmpty, !message.contains("\0") else { throw UserError("请填写有效的提交信息。") }
        let repo = review.repo
        let current = try await checked(repo)
        try checkOperation(current)
        let oldPaths = Set(repo.stagedChanges.map(\.path))
        let newPaths = Set(current.stagedChanges.map(\.path))
        if oldPaths != newPaths {
            let added = newPaths.subtracting(oldPaths).sorted().map { "+ " + $0 }
            let removed = oldPaths.subtracting(newPaths).sorted().map { "− " + $0 }
            throw UserError(([changed.message] + added + removed).joined(separator: "\n"))
        }
        guard !current.changes.contains(where: \.conflict), try await entries(repo) == review.entries else { throw changed }
    }

    static func commit(_ review: CommitReview, message: String) async throws -> CommitResult {
        try await validateCommit(review, message: message)
        let repo = review.repo
        guard let tree = repo.worktree else { throw UserError("无法核实 Git 工作树。") }
        // Keep concurrent staging out of this commit. Never copy the private index back.
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("Nextline-commit-\(UUID().uuidString)")
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: directory) }
        let index = directory.appendingPathComponent("index")
        let source = tree.gitDirectory.appendingPathComponent("index")
        let info = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink == false else { throw changed }
        try fm.copyItem(at: source, to: index)
        guard try await entries(repo, index: index) == review.entries else { throw changed }
        let expected = String(decoding: try await run(repo.root, ["write-tree"], index: index), as: UTF8.self).trimmed
        let verified = try await checked(repo)
        try checkOperation(verified)
        guard try await entries(repo) == review.entries else { throw changed }
        _ = try await run(repo.root, ["commit", "--quiet", "--file=-"], input: Data(message.utf8), index: index)

        let after = await status(repo.root)
        guard after.failure == nil, after.worktree == tree, after.branch == repo.branch,
              !after.head.isEmpty, after.head != repo.head, after.head != "(initial)" else {
            throw UserError("Git 已结束提交，但无法核对当前分支。请先查看本地历史，避免重复提交。")
        }
        let expectedParent = repo.head == "(initial)" ? "" : repo.head
        let metadata = try? await text(repo.root, ["show", "-s", "--no-show-signature", "--format=%T%n%P", after.head])
        return CommitResult(repo: repo, id: after.head, verified: metadata == "\(expected)\n\(expectedParent)\n")
    }
}
