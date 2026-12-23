import Foundation

struct Change: Identifiable, Equatable, Sendable {
    let path: String
    var original: String?
    let xy: String
    var id: String { path }
    var untracked: Bool { xy == "??" }
    var conflict: Bool { ["DD", "AU", "UD", "UA", "DU", "AA", "UU"].contains(xy) }
    var staged: Bool { !untracked && !conflict && xy.first != "." }
    var unstaged: Bool { !untracked && !conflict && xy.last != "." }
}

struct Repository: Identifiable, Equatable, Sendable {
    let root: URL
    var id: String { root.path }
    var branch = ""
    var head = ""
    var upstream = ""
    var ahead = 0
    var behind = 0
    var changes: [Change] = []
    var externalGitDirectories: [String] = []
    var failure: String?
    var title: String { branch == "(detached)" ? "分离 · " + String(head.prefix(8)) : branch }
    var dirty: Bool { !changes.isEmpty }

    static func parse(_ data: Data, at url: URL) throws -> Self {
        var repo = Self(root: url)
        var lines = data.split(separator: 0).makeIterator()
        while let line = lines.next() {
            guard let text = String(data: line, encoding: .utf8) else {
                throw UserError("仓库包含非 UTF-8 文件名，请在终端中检查。")
            }
            if text.hasPrefix("# ") {
                let parts = text.split(separator: " ", maxSplits: 2)
                guard parts.count == 3 else { continue }
                switch parts[1] {
                case "branch.head": repo.branch = String(parts[2])
                case "branch.oid": repo.head = String(parts[2])
                case "branch.upstream": repo.upstream = String(parts[2])
                case "branch.ab":
                    let counts = parts[2].split(separator: " ")
                    repo.ahead = Int(counts.first ?? "0") ?? 0
                    repo.behind = -(Int(counts.last ?? "0") ?? 0)
                default: break
                }
            } else if text.hasPrefix("? ") {
                repo.changes.append(Change(path: String(text.dropFirst(2)), xy: "??"))
            } else if let kind = text.first, let count = [Character("1"): 8, "2": 9, "u": 10][kind] {
                let parts = text.split(separator: " ", maxSplits: count, omittingEmptySubsequences: false)
                guard parts.count == count + 1 else { throw UserError("无法识别 Git 状态。") }
                var original: String?
                if kind == "2" {
                    guard let line = lines.next(), let from = String(data: line, encoding: .utf8) else {
                        throw UserError("重命名记录不完整。")
                    }
                    original = from
                }
                repo.changes.append(Change(path: String(parts[count]), original: original, xy: String(parts[1])))
            }
        }
        return repo
    }
}

enum Git {
    static func discover(_ project: Project) -> [URL] {
        guard !project.isHome else { return [] }
        let fm = FileManager.default
        let excluded: Set<String> = [".git", ".build", ".swiftpm", "dist", "build", ".cache", "node_modules",
                                     "vendor", "Pods", "DerivedData", "target", ".venv", ".next", ".gradle"]
        var pending = [(project.directory, 0)]
        var urls: [URL] = []
        while let (dir, depth) = pending.popLast(), !Task.isCancelled {
            if fm.fileExists(atPath: dir.appendingPathComponent(".git").path) { urls.append(dir) }
            guard depth < 3, let children = try? fm.contentsOfDirectory(at: dir,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey],
                    options: [.skipsHiddenFiles]) else { continue }
            for child in children where !excluded.contains(child.lastPathComponent) {
                guard let properties = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]),
                      properties.isDirectory == true, properties.isSymbolicLink != true, properties.isPackage != true else { continue }
                pending.append((child, depth + 1))
            }
        }
        urls += project.includedRepos.map { URL(fileURLWithPath: $0) }
        var seen = Set<String>()
        return urls.map { $0.resolvingSymlinksInPath() }
            .filter { !project.ignoredRepos.contains($0.path) && seen.insert($0.path).inserted }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    // Drain both pipes independently. Blocking a cooperative worker on one can deadlock a full second pipe.
    private static func read(_ handle: FileHandle, limit: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                defer { try? handle.close() }
                do {
                    var data = Data()
                    while let part = try handle.read(upToCount: 64 * 1024), !part.isEmpty {
                        if data.count <= limit { data.append(part.prefix(limit + 1 - data.count)) }
                    }
                    continuation.resume(returning: data)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    static func run(_ root: URL, _ args: [String], limit: Int = 32_000_000) async throws -> Data {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = root
        process.arguments = ["--no-optional-locks", "--literal-pathspecs", "-c", "color.ui=false"] + args
        var env = ProcessInfo.processInfo.environment
        for key in env.keys where key.hasPrefix("GIT_") { env.removeValue(forKey: key) }
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["LC_ALL"] = "C"
        env["PATH"] = (env["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin"
        env["GIT_NO_LAZY_FETCH"] = "1"
        process.environment = env
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        async let stdout = read(output.fileHandleForReading, limit: limit)
        async let stderr = read(errors.fileHandleForReading, limit: 4096)
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() }
            catch {
                process.terminationHandler = nil
                try? output.fileHandleForWriting.close()
                try? errors.fileHandleForWriting.close()
                continuation.resume(throwing: error)
            }
        }
        let (data, diagnostic) = try await (stdout, stderr)
        try Task.checkCancellation()
        guard status == 0 else {
            var text = String(decoding: diagnostic.prefix(4096), as: UTF8.self).trimmed
            text = text.replacingOccurrences(of: #"(https?://)[^/\s@]+@"#, with: "$1••••@", options: .regularExpression)
            throw UserError(text.isEmpty ? "Git 未能完成操作（\(status)）" : text)
        }
        guard data.count <= limit else { throw UserError("内容超出预览上限，请在终端中查看。") }
        return data
    }

    static func text(_ root: URL, _ args: [String], limit: Int = 2_000_000) async throws -> String {
        String(decoding: try await run(root, args, limit: limit), as: UTF8.self)
    }

    static func status(_ root: URL) async -> Repository {
        do {
            let actual = try await text(root, ["rev-parse", "--show-toplevel"])
            guard actual.hasSuffix("\n"),
                  URL(fileURLWithPath: String(actual.dropLast())).resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path else {
                throw UserError("此目录已不再是原工作树根目录，请重新关联。")
            }
            let data = try await run(root, ["-c", "core.fsmonitor=false", "status", "--porcelain=v2", "--branch", "--untracked-files=all", "-z"])
            var repo = try Repository.parse(data, at: root)
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path, isDirectory: &directory),
               !directory.boolValue {
                for flag in ["--git-dir", "--git-common-dir"] {
                    let raw = try await text(root, ["rev-parse", "--path-format=absolute", flag])
                    guard raw.first == "/", raw.last == "\n" else { continue }
                    let url = URL(fileURLWithPath: String(raw.dropLast())).resolvingSymlinksInPath()
                    if !url.inside(root), !repo.externalGitDirectories.contains(url.path) {
                        repo.externalGitDirectories.append(url.path)
                    }
                }
            }
            return repo
        } catch { return Repository(root: root, failure: error.localizedDescription) }
    }

    static func diff(_ repo: Repository, change: Change, staged: Bool) async throws -> Data {
        if change.untracked {
            let file = repo.root.appendingPathComponent(change.path)
            let attr = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard attr.isRegularFile == true, attr.isSymbolicLink == false, file.inside(repo.root),
                  let bytes = attr.fileSize, bytes <= 1_000_000 else { throw UserError("仅预览 1 MB 内的普通文本文件。") }
            let data = try Data(contentsOf: file)
            guard !data.contains(0), let text = String(data: data, encoding: .utf8) else { throw UserError("二进制内容无法预览。") }
            return Data(text.split(separator: "\n", omittingEmptySubsequences: false).map { "+" + $0 }.joined(separator: "\n").utf8)
        }
        return try await run(repo.root, ["diff", "--no-color", "--no-ext-diff", "--no-textconv"] +
            (staged ? ["--cached"] : []) + ["--", change.path] + (change.original.map { [$0] } ?? []), limit: 2_000_000)
    }
}
