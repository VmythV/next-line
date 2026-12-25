import Foundation

struct GitStash: Identifiable, Sendable {
    let commit: GitCommit
    let index: Int
    var selector: String { "stash@{\(index)}" }
    var id: String { commit.id + selector }
}

extension Git {
    static func stashes(_ repo: Repository) async throws -> [GitStash] {
        let data = try await run(repo.root, ["stash", "list", "-z", "--no-show-signature", "--format=%H%x00%ct%x00%gs"],
                                 limit: 4_000_000)
        return try records(data, fields: 3).enumerated().map { index, row in
            GitStash(commit: GitCommit(repo: repo, oid: row[0], date: Date(timeIntervalSince1970: Double(row[1]) ?? 0),
                                       subject: row[2]), index: index)
        }
    }

    static func stashDiff(_ stash: GitStash) async throws -> Data {
        try await run(stash.commit.repo.root, ["stash", "show", "--include-untracked", "-p", "--no-ext-diff",
                                                "--no-textconv", stash.commit.oid], limit: 2_000_000)
    }

    static func stash(_ repo: Repository, message: String, includeUntracked: Bool) async throws {
        guard !message.trimmed.isEmpty, !message.contains("\0") else { throw UserError("请填写搁置说明。") }
        let current = try await editable(repo)
        guard current.head != "(initial)" else { throw UserError("请先完成首次提交。") }
        let files = current.changes.filter { includeUntracked || !$0.untracked }
        guard !files.isEmpty else { throw UserError("没有可搁置的改动。") }
        guard files == repo.changes.filter({ includeUntracked || !$0.untracked }) else {
            throw UserError("待搁置的文件已变化，请核对后重试。")
        }
        for file in files {
            var directory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: repo.root.appendingPathComponent(file.path).path,
                                                        isDirectory: &directory)
            if file.path.hasSuffix("/") || file.submodule.hasPrefix("S") || (exists && directory.boolValue) {
                throw UserError("「\(file.path)」涉及目录或嵌套仓库，请先分别处理。")
            }
        }
        // Git's internal cleanup uses its own pathspecs. No user paths are passed to stash push.
        var args = ["--no-literal-pathspecs", "stash", "push", "--message", message.trimmed]
        if includeUntracked { args.append("--include-untracked") }
        let result = try await text(repo.root, args)
        guard result.trimmed != "No local changes to save" else { throw UserError("没有可搁置的改动。") }
        let after = await status(repo.root)
        guard after.worktree == repo.worktree, after.branch == repo.branch, after.head == repo.head,
              !after.changes.contains(where: { includeUntracked || !$0.untracked }) else {
            throw UserError("已执行搁置，但工作树仍有变化。请核对搁置列表和本地改动。")
        }
    }

    static func applyStash(_ repo: Repository, _ stash: GitStash) async throws {
        guard stash.commit.belongs(to: repo) else { throw UserError("请选择当前仓库的搁置。") }
        _ = try await editable(repo)
        guard try await stashes(repo).contains(where: { $0.commit.oid == stash.commit.oid }) else {
            throw UserError("这条搁置已不在列表中，请刷新后重新选择。")
        }
        do { _ = try await run(repo.root, ["stash", "apply", stash.commit.oid]) }
        catch {
            if await status(repo.root).changes.contains(where: \.conflict) {
                throw UserError("应用时出现冲突，原搁置已保留。请到「拉取与合并」处理冲突。")
            }
            throw UserError("未能完整应用，原搁置已保留。请先核对工作树。\n\(error.localizedDescription)")
        }
    }

    static func dropStash(_ repo: Repository, _ stash: GitStash) async throws {
        _ = try await checked(repo)
        // Drop accepts only a position. Refuse if another writer shifted the reviewed entry.
        guard stash.commit.belongs(to: repo), stash.index >= 0,
              try await text(repo.root, ["rev-parse", "--verify", "--end-of-options", stash.selector]).trimmed == stash.commit.oid
        else { throw UserError("搁置列表已变化，未删除。请刷新并重新确认。") }
        _ = try await run(repo.root, ["stash", "drop", stash.selector])
    }
}
