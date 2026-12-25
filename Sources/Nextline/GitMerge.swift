import Foundation

struct PullSource: Equatable, Sendable {
    let endpoint: GitEndpoint
    let branch: String
    var ref: String { "refs/remotes/\(endpoint.name)/\(branch)" }
}

struct MergeReview: Sendable {
    let local: GitCommit
    let source: GitBranch
    let upstream: PullSource?
    let ahead: Int
    let behind: Int
    var repo: Repository { local.repo }
    var diverged: Bool { ahead > 0 && behind > 0 }
    var needsCleanTree: Bool { diverged && repo.changes.contains { !$0.untracked } }
}

extension Git {
    static func pullSource(_ repo: Repository) async throws -> PullSource {
        guard repo.head != "(initial)", repo.branch != "(detached)", !repo.upstream.isEmpty else {
            throw UserError("拉取需要已有提交并设置上游。可在推送预览中设置上游，或选择本地已有的分支合并。")
        }
        let target = try await remoteOptions(repo).target
        guard !target.remote.isEmpty, !target.branch.isEmpty else { throw UserError("未找到可拉取的上游分支。") }
        let endpoint = try await remoteEndpoint(repo, name: target.remote)
        let source = PullSource(endpoint: endpoint, branch: target.branch)
        let tracking = try await text(repo.root, ["for-each-ref", "--format=%(upstream)", "refs/heads/" + repo.branch])
        guard tracking == source.ref + "\n" else { throw UserError("上游使用自定义引用映射，请在仓库终端核对。") }
        return source
    }

    static func prepareMerge(_ repo: Repository, ref: String, upstream: PullSource? = nil) async throws -> MergeReview {
        let current = try await editable(repo)
        guard current.head != "(initial)", current.branch != "(detached)" else {
            throw UserError("请在已有提交的本地分支上操作。")
        }
        if let upstream {
            guard ref == upstream.ref, try await pullSource(current) == upstream else {
                throw UserError("上游已变化，请重新抓取并核对。")
            }
        }
        let branches = try await branches(current)
        guard let local = branches.first(where: \.current), local.tip.oid == current.head,
              let source = branches.first(where: { $0.ref == ref && !$0.current }) else {
            throw UserError("分支已变化，请刷新后重新选择来源。")
        }
        let counts = try await text(repo.root, ["rev-list", "--left-right", "--count", current.head + "..." + source.tip.oid, "--"])
            .split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        guard counts.count == 2 else { throw UserError("无法核实分支的领先与落后数量。") }
        return MergeReview(local: local.tip, source: source, upstream: upstream, ahead: counts[0], behind: counts[1])
    }

    // Some Git versions overwrite ignored files during non-fast-forward merges despite --no-overwrite-ignore.
    private static func protectLocalFiles(_ review: MergeReview) async throws {
        let root = review.repo.root
        let input = Data("\(review.local.oid) \(review.source.tip.oid)\n".utf8)
        let result = try await run(root, ["-c", "merge.conflictStyle=diff3", "merge-tree", "--write-tree", "--stdin",
                                          "--name-only", "--no-messages", "-z"], input: input)
        let fields = result.split(separator: 0)
        guard fields.count >= 2, fields[1].count == review.local.oid.count else {
            throw UserError("无法预检合并涉及的文件，请在仓库终端检查。")
        }
        let tree = String(decoding: fields[1], as: UTF8.self)
        let paths = try await run(root, ["diff-tree", "-r", "--no-commit-id", "--no-renames", "--name-only",
                                         "--diff-filter=A", "-z", review.local.oid, tree, "--"])
        try protectLocalFiles(paths.split(separator: 0), in: root, action: "合并")
    }

    static func protectLocalFiles(_ paths: [Data], in root: URL, action: String) throws {
        for entry in paths {
            guard let path = String(data: entry, encoding: .utf8) else { throw UserError("无法核对非 UTF-8 文件名。") }
            let parts = path.split(separator: "/")
            var url = root
            for (index, component) in parts.enumerated() {
                url.appendPathComponent(String(component))
                var info = stat()
                if lstat(url.path, &info) == 0 {
                    guard index < parts.count - 1, info.st_mode & S_IFMT == S_IFDIR else {
                        throw UserError("\(action)可能覆盖本地文件「\(path)」，已中止。请先移走或备份该文件。")
                    }
                } else if errno == ENOENT { break }
                else { throw UserError("无法检查本地路径「\(path)」，未\(action)。") }
            }
        }
    }

    static func startMerge(_ review: MergeReview, allowDivergence: Bool = false) async throws -> Repository {
        let repo = review.repo, source = review.source
        guard review.behind > 0 else { throw UserError("当前分支已包含来源提交。") }
        guard allowDivergence || !review.diverged else {
            throw UserError("两个分支已分叉，无法快进。请核对差异后单独确认合并。")
        }
        guard !review.needsCleanTree else { throw UserError("合并前请先提交或搁置已跟踪文件的改动。") }
        if let upstream = review.upstream, try await pullSource(repo) != upstream {
            throw UserError("上游或地址已变化，请重新预览。")
        }
        if review.diverged {
            _ = try await editable(repo)
            try await protectLocalFiles(review)
        }
        let current = try await editable(repo)
        guard current.changes == repo.changes, source.tip.belongs(to: current),
              try await text(repo.root, ["show-ref", "--verify", "--hash", "--", source.ref]).trimmed == source.tip.oid
        else { throw UserError("来源或本地改动已变化，请重新核对差异。") }

        let title = "Merge \(source.name) into \(repo.branch)"
        let args = ["-c", "branch.\(repo.branch).mergeOptions=", "-c", "submodule.recurse=false",
                    "-c", "merge.conflictStyle=diff3", "merge", "--no-autostash", "--no-overwrite-ignore",
                    "--no-rerere-autoupdate", "--no-edit"]
        let mode = review.diverged ? ["--no-ff", "--no-commit", "-m", title] : ["--ff-only"]
        do { _ = try await run(repo.root, args + mode + ["--", source.tip.oid]) }
        catch {
            let after = await status(repo.root)
            guard review.diverged, after.merging, after.changes.contains(where: \.conflict) else { throw error }
        }
        let after = await status(repo.root)
        guard after.worktree == repo.worktree, after.branch == repo.branch,
              after.head == (review.diverged ? repo.head : source.tip.oid), after.merging == review.diverged else {
            throw UserError("合并后状态与预览不一致，请先检查工作树和本地历史。")
        }
        if after.merging, try mergeHead(after) != source.tip.oid {
            throw UserError("实际合并来源已变化，请先检查工作树。")
        }
        return after
    }
}
