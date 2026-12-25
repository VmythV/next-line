import Foundation

struct MergeSession: Sendable {
    let repo: Repository
    let source: String?
    let index: Data
    let message: String
    var rebase: RebaseProgress?
    var conflicts: [Change] { repo.changes.filter(\.conflict) }
    var canContinue: Bool { source != nil && conflicts.isEmpty }
}

extension Git {
    static func mergeHead(_ repo: Repository) throws -> String? {
        guard let tree = repo.worktree else { throw UserError("无法定位工作树。") }
        let file = tree.gitDirectory.appendingPathComponent("MERGE_HEAD")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let head = try String(contentsOf: file, encoding: .utf8).trimmed
        guard head.count == repo.head.count, head.allSatisfy(\.isHexDigit) else {
            throw UserError("此合并包含多个来源或来源无法确认，请在仓库终端处理。")
        }
        return head
    }

    static func mergeSession(_ repo: Repository) async throws -> MergeSession {
        let current = try await checked(repo)
        let source = try mergeHead(current)
        let rebase = try rebaseProgress(current)
        try checkOperation(current, allowingMerge: source != nil, allowingRebase: rebase != nil)
        guard current.merging == (source != nil), source != nil || rebase != nil || current.changes.contains(where: \.conflict) else {
            throw UserError("合并或冲突状态已改变，请重新检查工作树。")
        }
        let index = try await entries(current)
        var message = ""
        if let source, let tree = current.worktree {
            let file = tree.gitDirectory.appendingPathComponent("MERGE_MSG")
            if let raw = try? Data(contentsOf: file) {
                let cleaned = try await run(repo.root, ["stripspace", "--strip-comments"], input: raw)
                guard let draft = String(data: cleaned, encoding: .utf8) else {
                    throw UserError("无法读取合并提交信息，请在仓库终端核对。")
                }
                message = draft.trimmingCharacters(in: .newlines)
            }
            if message.isEmpty { message = "Merge \(source.prefix(8)) into \(current.branch)" }
        }
        return MergeSession(repo: current, source: source, index: index, message: message, rebase: rebase)
    }

    static func validateSession(_ session: MergeSession) async throws {
        let current = try await checked(session.repo)
        try checkOperation(current, allowingMerge: session.source != nil, allowingRebase: session.rebase != nil)
        guard try rebaseProgress(current) == session.rebase, try mergeHead(current) == session.source,
              current.changes == session.repo.changes,
              try await entries(current) == session.index else {
            throw UserError("合并状态或暂存区已变化，请刷新后重新核对。")
        }
    }

    static func continueMerge(_ session: MergeSession, message: String) async throws -> String {
        guard session.canContinue, let source = session.source else { throw UserError("请先解决全部合并冲突。") }
        guard !message.trimmed.isEmpty, !message.contains("\0") else { throw UserError("请填写合并提交信息。") }
        let repo = session.repo
        try await validateSession(session)
        let expected = try await text(repo.root, ["write-tree"]).trimmed
        try await validateSession(session)
        _ = try await run(repo.root, ["commit", "--file=-"], input: Data(message.utf8))
        let after = await status(repo.root)
        guard after.worktree == repo.worktree, after.branch == repo.branch, !after.merging, after.head != repo.head,
              try await text(repo.root, ["show", "-s", "--no-show-signature", "--format=%T%n%P", after.head, "--"]) ==
                    "\(expected)\n\(repo.head) \(source)\n" else {
            throw UserError("无法核实合并提交的内容或父提交，请先查看本地历史，避免重复操作。")
        }
        return after.head
    }

    static func abortMerge(_ session: MergeSession) async throws {
        guard session.source != nil else { throw UserError("当前没有可中止的合并。") }
        try await validateSession(session)
        let repo = session.repo
        _ = try await run(repo.root, ["-c", "submodule.recurse=false", "merge", "--abort"])
        let after = await status(repo.root)
        guard after.worktree == repo.worktree, after.branch == repo.branch, after.head == repo.head, !after.merging else {
            throw UserError("未能核实中止后的状态，请先检查工作树。")
        }
    }
}
