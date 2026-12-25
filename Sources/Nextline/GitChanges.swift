import Foundation

struct GitDiff: Sendable {
    let data: Data
    let lines: [String]
    let hunks: [Int]
    let headers: [Int]
    let ignoringWhitespace: Bool

    init(_ data: Data, change: Change? = nil, staged: Bool = false, ignoringWhitespace: Bool = false) {
        self.data = data
        self.ignoringWhitespace = ignoringWhitespace
        let rows = data.split(separator: 10, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        lines = rows
        headers = rows.indices.filter { rows[$0].hasPrefix("@@ -") || rows[$0].hasPrefix("@@@ -") }
        // Only plain, single-file text modifications can safely be split.
        guard !ignoringWhitespace, let change, (staged ? change.xy.first : change.xy.last) == "M", !change.submodule.hasPrefix("S"),
              rows.count > 4, rows[0].hasPrefix("diff --git "), rows[1].hasPrefix("index "),
              rows[2].hasPrefix("--- "), rows[3].hasPrefix("+++ "), rows[4].hasPrefix("@@ -"),
              !rows.dropFirst().contains(where: { $0.hasPrefix("diff --git ") }),
              String(data: data, encoding: .utf8) != nil else {
            hunks = []
            return
        }
        hunks = headers
    }

    func patch(at line: Int, reverse: Bool) throws -> Data {
        guard hunks.contains(line) else { throw UserError("该差异无法按块处理，请使用整文件操作。") }
        let end = hunks.first { $0 > line } ?? lines.endIndex
        var part = Array(lines[line..<end])
        // Omitted hunks may shift later line numbers. Anchor both sides to the current index.
        let header = part[0].split(separator: " ", maxSplits: 3, omittingEmptySubsequences: false)
        guard header.count == 4, header[1].first == "-", header[2].first == "+" else {
            throw UserError("无法识别差异块的行号，请先刷新。")
        }
        let anchor = header[reverse ? 2 : 1].dropFirst().prefix { $0.isNumber }
        let oldCount = header[1].drop { $0 != "," }
        let newCount = header[2].drop { $0 != "," }
        part[0] = "@@ -\(anchor)\(oldCount) +\(anchor)\(newCount) \(header[3])"
        if end < lines.endIndex { part.append("") }
        return Data((lines.prefix(4) + part).joined(separator: "\n").utf8)
    }

    struct Pair: Identifiable {
        let id: Int
        let left: Int?
        let right: Int?
    }

    func pairedLines() -> [Pair] {
        guard let start = headers.first else { return [] }
        var pairs: [Pair] = []
        var i = start
        while i < lines.count {
            if lines[i].hasPrefix("-") || lines[i].hasPrefix("+") {
                let old = i
                while i < lines.count && lines[i].hasPrefix("-") { i += 1 }
                let new = i
                while i < lines.count && lines[i].hasPrefix("+") { i += 1 }
                for offset in 0..<max(new - old, i - new) {
                    pairs.append(Pair(id: old + offset, left: old + offset < new ? old + offset : nil,
                                      right: new + offset < i ? new + offset : nil))
                }
            } else {
                pairs.append(Pair(id: i, left: i, right: i))
                i += 1
            }
        }
        return pairs
    }
}

extension Git {
    static func checked(_ repo: Repository) async throws -> Repository {
        let current = await status(repo.root)
        if let failure = current.failure { throw UserError(failure) }
        guard let tree = current.worktree, tree == repo.worktree, !current.branch.isEmpty, !current.head.isEmpty,
              current.branch == repo.branch, current.head == repo.head else {
            throw UserError("工作树、分支或当前提交已变化，请刷新后重新核对。")
        }
        if FileManager.default.fileExists(atPath: tree.gitDirectory.appendingPathComponent("index.lock").path) {
            throw UserError("暂存区正被其他 Git 操作锁定。请等待操作结束后刷新重试。")
        }
        return current
    }

    static func changeFiles(_ repo: Repository, changes: [Change], unstage: Bool) async throws {
        let current = try await checked(repo)
        let available = Set(current.changes)
        guard !changes.isEmpty, changes.allSatisfy({ change in
            (unstage ? change.staged : change.canStage) && available.contains(change)
        }) else { throw UserError("所选文件状态已变化，请刷新后重新选择。") }
        let paths = Set(changes.flatMap { $0.paths(staged: unstage) })
        guard paths.allSatisfy({ !$0.isEmpty && !$0.hasSuffix("/") }) else {
            throw UserError("请在对应仓库内选择具体文件。")
        }
        // Even a literal pathspec can also stage children when a file becomes a directory.
        let allPaths = Set(current.changes.flatMap { $0.paths(staged: $0.staged) })
        for path in allPaths {
            for slash in path.indices where path[slash] == "/" {
                let parent = String(path[..<slash])
                if allPaths.contains(parent) && (paths.contains(parent) || paths.contains(path)) {
                    throw UserError("「\(parent)」涉及文件与目录互换，可能影响其他文件。请在终端中核对并处理。")
                }
            }
        }
        let input = Data((paths.joined(separator: "\0") + "\0").utf8)
        let args = unstage ? ["reset", "--quiet"] : ["add", "--all"]
        _ = try await run(repo.root, args + ["--pathspec-from-file=-", "--pathspec-file-nul"], input: input)
    }

    static func discard(_ repo: Repository, change: Change, preview: GitDiff) async throws {
        let stale = UserError("无法核实当前文件或差异已变化，未丢弃改动。请刷新并重新核对。")
        guard change.canDiscard, !preview.ignoringWhitespace, !preview.data.isEmpty else { throw stale }
        let current = try await editable(repo)
        guard current.changes.contains(change) else { throw stale }
        let path = change.path, file = repo.root.appendingPathComponent(change.path)
        guard file.inside(repo.root), file.resolvingSymlinksInPath().path == file.path else { throw stale }
        let entries = try await run(repo.root, ["ls-files", "--stage", "-z", "--", path]).split(separator: 0)
        guard entries.count == 1, let entry = entries.first, let separator = entry.firstIndex(of: 9),
              entry[entry.index(after: separator)...].elementsEqual(path.utf8),
              entry.starts(with: "100644 ".utf8) || entry.starts(with: "100755 ".utf8) else { throw stale }
        var info = stat()
        if lstat(file.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG, change.xy.last != "D" else { throw stale }
        } else if errno != ENOENT || change.xy.last != "D" { throw stale }
        guard try await diff(current, change: change, staged: false) == preview.data else { throw stale }
        _ = try await run(repo.root, ["restore", "--worktree", "--no-recurse-submodules", "--", path])
    }

    static func changeHunk(_ repo: Repository, change: Change, unstage: Bool,
                           preview: GitDiff, line: Int) async throws {
        let patch = try preview.patch(at: line, reverse: unstage)
        let current = try await checked(repo)
        let stale = UserError("文件内容已变化，未应用旧差异块。请核对刷新后的差异。")
        guard current.changes.contains(change), unstage ? change.staged : change.canStage else { throw stale }
        let args = ["-c", "apply.ignoreWhitespace=no", "apply", "--cached", "--whitespace=nowarn"]
            + (unstage ? ["--reverse"] : [])
        _ = try await run(repo.root, args + ["--check", "-"], input: patch)
        guard try await diff(current, change: change, staged: unstage) == preview.data else { throw stale }
        _ = try await run(repo.root, args + ["-"], input: patch)
    }
}
