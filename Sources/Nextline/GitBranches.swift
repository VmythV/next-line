import Foundation

struct GitBranch: Identifiable, Sendable {
    let ref: String
    let tip: GitCommit
    let current: Bool
    let occupiedPath: String
    let recent: Int?
    var id: String { ref }
    var remote: Bool { ref.hasPrefix("refs/remotes/") }
    var name: String { String(ref.dropFirst(remote ? "refs/remotes/".count : "refs/heads/".count)) }
}

enum BranchTarget: Sendable {
    case local(GitBranch)
    case create(String, from: GitCommit?)
    case track(String, from: GitBranch)
}

extension Git {
    static func branches(_ repo: Repository) async throws -> [GitBranch] {
        let format = "%(refname)%00%(objectname)%00%(HEAD)%00%(symref)%00%(worktreepath)%00%(committerdate:unix)%00%(subject)%00"
        var data = try await run(repo.root, ["for-each-ref", "--sort=-committerdate", "--format=" + format,
                                             "refs/heads", "refs/remotes"], limit: 8_000_000)
        if data.last == 10 { data.removeLast() }
        let rows = try records(data, fields: 7)
        var recent = [repo.branch]
        if repo.head != "(initial)" {
            let log = try await text(repo.root, ["reflog", "show", "--format=%gs", "-n", "100", "HEAD"])
            for line in log.split(separator: "\n") where line.hasPrefix("checkout: moving from ") {
                let words = line.split(separator: " ")
                if words.count == 6 { recent += [String(words[5]), String(words[3])] }
            }
        }
        return rows.compactMap { row in
            guard row[3].isEmpty else { return nil }
            let ref = row[0].hasPrefix("\n") ? String(row[0].dropFirst()) : row[0]
            let tip = GitCommit(repo: repo, oid: row[1], date: Date(timeIntervalSince1970: Double(row[5]) ?? 0), subject: row[6])
            let rank = ref.hasPrefix("refs/heads/") ? recent.firstIndex(of: String(ref.dropFirst("refs/heads/".count))) : nil
            return GitBranch(ref: ref, tip: tip, current: row[2] == "*", occupiedPath: row[2] == "*" ? "" : row[4], recent: rank)
        }
    }

    static func editable(_ repo: Repository) async throws -> Repository {
        let current = try await checked(repo)
        try checkOperation(current)
        guard !current.changes.contains(where: \.conflict) else { throw UserError("请先解决此工作树中的冲突。") }
        return current
    }

    static func validateBranch(_ name: String, in repo: Repository) async throws {
        guard !name.isEmpty, name != "HEAD", !name.hasPrefix("-"), !name.hasPrefix("refs/"), !name.contains("\0")
        else { throw UserError("请检查分支名称。") }
        do { _ = try await run(repo.root, ["check-ref-format", "refs/heads/" + name]) }
        catch { throw UserError("分支名无效，请检查空格、斜线和特殊字符。") }
    }

    static func switchBranch(_ repo: Repository, to target: BranchTarget) async throws {
        var args = ["switch", "--no-guess", "--no-recurse-submodules", "--no-overwrite-ignore"]
        let name: String
        let expected: String
        let source: GitBranch?
        switch target {
        case .local(let branch):
            guard !branch.remote, !branch.current else { throw UserError("请选择其他本地分支。") }
            guard branch.occupiedPath.isEmpty else { throw UserError("分支已被其他工作树使用。请打开 \(branch.occupiedPath)") }
            name = branch.name
            expected = branch.tip.oid
            source = branch
            args += ["--", name]
        case .create(let newName, let commit):
            guard commit?.belongs(to: repo) != false else { throw UserError("请从当前仓库的提交创建分支。") }
            name = newName
            expected = commit?.oid ?? repo.head
            source = nil
            args += ["--no-track", "-c", name]
            if expected != "(initial)" { args.append(expected) }
        case .track(let newName, let branch):
            guard branch.remote else { throw UserError("请选择远端分支。") }
            name = newName
            expected = branch.tip.oid
            source = branch
            args += ["--track=direct", "-c", name, branch.ref]
        }
        guard expected == "(initial)" || ([40, 64].contains(expected.count) && expected.allSatisfy(\.isHexDigit))
        else { throw UserError("请检查分支名称和起始提交。") }
        try await validateBranch(name, in: repo)
        _ = try await editable(repo)
        if let source {
            guard source.tip.belongs(to: repo),
                  try await text(repo.root, ["show-ref", "--verify", "--hash", "--", source.ref]).trimmed == expected
            else { throw UserError("目标分支已变化，请刷新后重新核对。") }
        }
        do { _ = try await run(repo.root, args) }
        catch let error as UserError where error.message.contains("would be overwritten") || error.message.contains("would be removed") {
            let paths = error.message.split(separator: "\n").filter { $0.first == "\t" }.map { $0.trimmingCharacters(in: .whitespaces) }
            let affected = paths.isEmpty ? "" : "\n" + paths.joined(separator: "\n")
            throw UserError("切换可能覆盖本地文件，已中止。请先检查或搁置改动。\(affected)")
        }
        let current = await status(repo.root)
        guard current.worktree == repo.worktree, current.branch == name, current.head == expected else {
            throw UserError("切换后分支或提交与预期不一致，请检查当前工作树。")
        }
    }
}
