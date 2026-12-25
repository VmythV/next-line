import Foundation

struct GitCommit: Identifiable, Sendable {
    let repo: Repository
    let oid: String
    let date: Date
    let subject: String
    var author = ""
    var refs = ""
    var parents: [String] = []
    var id: String { repo.id + "\0" + oid }
    var shortID: String { String(oid.prefix(8)) }

    func belongs(to other: Repository) -> Bool {
        repo.id == other.id && repo.worktree != nil && repo.worktree == other.worktree
    }
}

struct HistoryFilter: Hashable, Sendable {
    var branch = ""
    var author = ""
    var keyword = ""
    var hash = ""
    var path = ""
}

struct HistoryPage: Sendable {
    var commits = [GitCommit]()
    var more = false
}

extension Git {
    static func records(_ data: Data, fields: Int) throws -> [[String]] {
        guard !data.isEmpty else { return [] }
        var values = data.split(separator: 0, omittingEmptySubsequences: false)
        guard values.removeLast().isEmpty, values.count.isMultiple(of: fields) else {
            throw UserError("Git 记录不完整，请刷新后重试。")
        }
        return try stride(from: 0, to: values.count, by: fields).map { i in
            try values[i..<(i + fields)].map {
                guard let value = String(data: $0, encoding: .utf8) else { throw UserError("无法读取非 UTF-8 的 Git 记录。") }
                return value
            }
        }
    }

    static func history(_ repo: Repository, filter: HistoryFilter, skip: Int = 0, count: Int = 60) async throws -> HistoryPage {
        if let failure = repo.failure { throw UserError(failure) }
        guard ![filter.author, filter.path, filter.keyword, filter.branch].contains(where: { $0.contains("\0") }),
              filter.branch.isEmpty || filter.branch.hasPrefix("refs/heads/") || filter.branch.hasPrefix("refs/remotes/")
        else { throw UserError("请检查筛选条件。") }
        var args = ["log", "--date-order", "--no-show-signature", "--no-notes", "--decorate=short", "-z",
                    "--format=%H%x00%ct%x00%s%x00%an%x00%D%x00%P", "--skip=\(skip)", "--max-count=\(count + 1)",
                    "--fixed-strings", "--regexp-ignore-case"]
        if !filter.author.isEmpty { args.append("--author=" + filter.author) }
        if !filter.keyword.isEmpty { args.append("--grep=" + filter.keyword) }
        let hash = filter.hash.trimmed.lowercased()
        if !hash.isEmpty {
            guard (4...64).contains(hash.count), hash.allSatisfy(\.isHexDigit) else {
                throw UserError("请输入至少 4 位十六进制提交编号。")
            }
            let matches = try await text(repo.root, ["rev-parse", "--disambiguate=" + hash]).split(separator: "\n")
            guard let first = matches.first else { return HistoryPage() }
            guard matches.count == 1 else { throw UserError("编号匹配多个对象，请再输入几位。") }
            let oid = String(first)
            guard try await text(repo.root, ["cat-file", "-t", oid]).trimmed == "commit" else { return HistoryPage() }
            let refs = filter.branch.isEmpty ? ["refs/heads", "refs/remotes", "refs/tags"] : [filter.branch]
            let containing = try await text(repo.root, ["for-each-ref", "--count=1", "--contains=" + oid, "--format=%(refname)"] + refs)
            if containing.isEmpty {
                guard filter.branch.isEmpty, repo.branch == "(detached)",
                      try await text(repo.root, ["merge-base", repo.head, oid]).trimmed == oid else { return HistoryPage() }
            }
            args += ["--no-walk", oid]
        } else if !filter.branch.isEmpty {
            args.append(filter.branch)
        } else {
            args += ["--branches", "--remotes", "--tags"]
            if repo.branch == "(detached)" { args.append(repo.head) }
        }
        args.append("--")
        if !filter.path.isEmpty { args.append(filter.path) }
        let rows = try records(await run(repo.root, args, limit: 4_000_000), fields: 6)
        let commits = rows.prefix(count).map { row in
            GitCommit(repo: repo, oid: row[0], date: Date(timeIntervalSince1970: Double(row[1]) ?? 0), subject: row[2],
                      author: row[3], refs: row[4], parents: row[5].split(separator: " ").map(String.init))
        }
        return HistoryPage(commits: commits, more: rows.count > count)
    }

    private static func treeDiff(_ target: GitCommit, from base: GitCommit?, options: [String], paths: [String] = []) async throws -> Data {
        if let base, !base.belongs(to: target.repo) { throw UserError("只能比较同一个仓库中的两个提交。") }
        let ids = [base?.oid, target.oid].compactMap { $0 }
        guard ids.allSatisfy({ [40, 64].contains($0.count) && $0.allSatisfy(\.isHexDigit) }) else {
            throw UserError("无法核实提交编号。")
        }
        let args = ["diff-tree", "-r", "--root", "--diff-merges=first-parent", "--no-commit-id", "--find-renames",
                    "--no-ext-diff", "--no-textconv", "--submodule=short"]
        return try await run(target.repo.root, args + options + ids + ["--"] + paths, limit: 2_000_000)
    }

    static func files(_ target: GitCommit, from base: GitCommit? = nil) async throws -> [Change] {
        let data = try await treeDiff(target, from: base, options: ["--name-status", "-z"])
        var parts = data.split(separator: 0).makeIterator()
        func path() throws -> String {
            guard let part = parts.next(), let path = String(data: part, encoding: .utf8) else {
                throw UserError("无法识别提交中的文件名。")
            }
            return path
        }
        var files = [Change]()
        while let status = parts.next() {
            let kind = String(decoding: status.prefix(1), as: UTF8.self)
            let original = kind == "R" || kind == "C" ? try path() : nil
            files.append(Change(path: try path(), original: original, xy: kind))
        }
        return files
    }

    static func patch(_ target: GitCommit, from base: GitCommit? = nil, file: Change) async throws -> Data {
        try await treeDiff(target, from: base, options: ["-p"], paths: file.paths(staged: true))
    }
}
