import Foundation

struct Change: Identifiable, Hashable, Sendable {
    let path: String
    var original: String?
    let xy: String
    var submodule = ""
    var id: String { path }
    var untracked: Bool { xy == "??" }
    var conflict: Bool { ["DD", "AU", "UD", "UA", "DU", "AA", "UU"].contains(xy) }
    var staged: Bool { !untracked && !conflict && xy.first != "." }
    var unstaged: Bool { !untracked && !conflict && xy.last != "." }
    var canDiscard: Bool {
        unstaged && (xy.last == "M" || xy.last == "D") && !submodule.hasPrefix("S") && original == nil
    }
    var canStage: Bool {
        (unstaged || untracked) && !path.hasSuffix("/") && (!submodule.hasPrefix("S") || submodule.hasPrefix("SC") || xy.last == "D")
    }

    func paths(staged: Bool) -> [String] {
        if let original, (staged ? xy.first : xy.last) == "R" { return [path, original] }
        return [path]
    }
}

struct Worktree: Equatable, Sendable {
    let gitDirectory: URL
    let commonDirectory: URL
    let identity: String
}

struct Repository: Identifiable, Equatable, Sendable {
    let root: URL
    var id: String { root.path }
    var branch = ""
    var head = ""
    var upstream = ""
    var ahead = 0
    var behind = 0
    var trackingKnown = false
    var merging = false
    var rebasing = false
    var uninitializedModules: [String] = []
    var changes: [Change] = []
    var worktree: Worktree?
    var externalGitDirectories: [String] = []
    var failure: String?
    var title: String { branch == "(detached)" ? "分离 · " + String(head.prefix(8)) : branch }
    var upstreamLabel: String {
        if head == "(initial)" { return "尚无提交" }
        if branch == "(detached)" { return "分离头指针" }
        if upstream.isEmpty { return "未设置上游" }
        return trackingKnown ? upstream : "未获取 · \(upstream)"
    }
    var dirty: Bool { !changes.isEmpty }
    var stagedChanges: [Change] { changes.filter(\.staged) }
    var draftKey: String {
        [id, worktree?.identity ?? "", branch, branch == "(detached)" ? head : ""].joined(separator: "\0")
    }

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
                    if counts.count == 2, counts[0].first == "+", counts[1].first == "-",
                       let ahead = Int(counts[0]), let behind = Int(counts[1].dropFirst()) {
                        repo.trackingKnown = true
                        repo.ahead = ahead
                        repo.behind = behind
                    }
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
                repo.changes.append(Change(path: String(parts[count]), original: original, xy: String(parts[1]),
                                           submodule: String(parts[2])))
            }
        }
        return repo
    }
}

enum Git {
    @TaskLocal static var executable = URL(fileURLWithPath: "/usr/bin/git")
    private static let unavailable = UserError("本机 Git 不可用。请安装或修复 Xcode 命令行工具，然后重新检测。")

    static func discover(_ project: Project, inside folder: URL? = nil, found: ((URL) -> Void)? = nil) -> [URL] {
        guard !project.isHome else { return [] }
        let start = folder?.resolvingSymlinksInPath() ?? project.directory
        guard start.inside(project.directory) else { return [] }
        let fm = FileManager.default
        let excluded: Set<String> = [".git", ".build", ".swiftpm", "dist", "build", ".cache", "node_modules",
                                     "vendor", "Pods", "DerivedData", "target", ".venv", ".next", ".gradle"]
        var pending = [(start, 0)]
        var urls: [URL] = []
        var seen = Set(project.ignoredRepos)
        func include(_ root: URL) {
            let url = root.resolvingSymlinksInPath()
            guard seen.insert(url.path).inserted else { return }
            urls.append(url)
            found?(url)
        }
        if folder == nil {
            for path in project.includedRepos {
                let url = URL(fileURLWithPath: path)
                if path.hasPrefix(project.path + "/"), !url.inside(project.directory) { continue }
                include(url)
            }
        }
        while let (dir, depth) = pending.popLast(), !Task.isCancelled {
            if fm.fileExists(atPath: dir.appendingPathComponent(".git").path) { include(dir) }
            guard folder != nil || depth < 3, let children = try? fm.contentsOfDirectory(at: dir,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey],
                    options: [.skipsHiddenFiles]) else { continue }
            for child in children where !excluded.contains(child.lastPathComponent) {
                guard let properties = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]),
                      properties.isDirectory == true, properties.isSymbolicLink != true, properties.isPackage != true else { continue }
                pending.append((child, depth + 1))
            }
        }
        return urls.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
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

    // An unlinked file keeps patches and messages out of argv without blocking on a full stdin pipe.
    private static func standardInput(_ data: Data) throws -> FileHandle {
        var path = Array(FileManager.default.temporaryDirectory.appendingPathComponent("nextline-stdin.XXXXXX").path.utf8CString)
        let fd = mkostemp(&path, O_CLOEXEC)
        guard fd >= 0 else { throw UserError("无法创建 Git 输入文件。请检查临时目录的写入权限。") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard unlink(path) == 0 else { throw UserError("无法安全准备 Git 输入。") }
        try handle.write(contentsOf: data)
        try handle.seek(toOffset: 0)
        return handle
    }

    // ShellPane launches PTYs on the main actor. An inherited writer prevents Git from reaching EOF.
    @MainActor static func processPipe() throws -> Pipe {
        let pipe = Pipe()
        for handle in [pipe.fileHandleForReading, pipe.fileHandleForWriting] {
            guard fcntl(handle.fileDescriptor, F_SETFD, FD_CLOEXEC) == 0 else {
                throw UserError("无法隔离 Git 进程的输出。")
            }
        }
        return pipe
    }

    static func run(_ root: URL, _ args: [String], limit: Int = 32_000_000,
                    input: Data? = nil, index: URL? = nil, endpoint: GitEndpoint? = nil,
                    rebase: RebaseEditors? = nil) async throws -> Data {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = root
        process.arguments = ["--no-optional-locks", "--literal-pathspecs", "-c", "color.ui=false"] + args
        var env = ProcessInfo.processInfo.environment
        for key in env.keys where key.hasPrefix("GIT_") { env.removeValue(forKey: key) }
        if let index { env["GIT_INDEX_FILE"] = index.path }
        endpoint?.pin(in: &env)
        rebase?.configure(&env)
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["LC_ALL"] = "C"
        env["PATH"] = (env["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin"
        env["GIT_NO_LAZY_FETCH"] = "1"
        process.environment = env
        let (output, errors) = try await MainActor.run { (try processPipe(), try processPipe()) }
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = try input.map(standardInput) ?? FileHandle.nullDevice
        async let stdout = read(output.fileHandleForReading, limit: limit)
        async let stderr = read(errors.fileHandleForReading, limit: 4096)
        let timeout = endpoint == nil ? nil : Task {
            try await Task.sleep(for: .seconds(120))
            if process.isRunning { process.terminate() }
        }
        defer { timeout?.cancel() }
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() }
            catch {
                process.terminationHandler = nil
                try? output.fileHandleForWriting.close()
                try? errors.fileHandleForWriting.close()
                continuation.resume(throwing: FileManager.default.isExecutableFile(atPath: executable.path) ? error : unavailable)
            }
        }
        let (data, diagnostic) = try await (stdout, stderr)
        try Task.checkCancellation()
        guard status == 0 else {
            let text = GitEndpoint.redacted(String(decoding: diagnostic.prefix(4096), as: UTF8.self).trimmed)
            if text.hasPrefix("xcode-select:") || text.hasPrefix("xcrun: error: invalid active developer path") {
                throw unavailable
            }
            if endpoint != nil {
                if text.contains("Authentication failed") || text.contains("could not read") || text.contains("Permission denied") {
                    throw UserError("远端认证失败，请在该仓库终端完成认证后重新核对。")
                }
                let report = String(decoding: data.prefix(4096), as: UTF8.self)
                if text.contains("couldn't find remote ref") {
                    throw UserError("远端未找到此分支，请重新检查上游设置。")
                }
                if args.first == "fetch" {
                    throw UserError("抓取失败，请检查远端地址、网络和访问权限后重试。")
                }
                if report.contains("non-fast-forward") || report.contains("fetch first") {
                    throw UserError("远端分支已有其他提交，推送被拒绝。请重新预览并抓取比较。")
                }
                if text.contains("rejected") || text.contains("failed to push") {
                    throw UserError("推送被拒绝。请检查远端分支、推送权限和仓库钩子。")
                }
                throw UserError("无法完成远端操作，请检查地址、网络和认证后重新核对。")
            }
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
            let actual = try await text(root, ["rev-parse", "--path-format=absolute", "--show-toplevel",
                                               "--absolute-git-dir", "--git-common-dir"])
            let dirs = actual.split(separator: "\n", omittingEmptySubsequences: false).dropLast()
                .map { URL(fileURLWithPath: String($0)).resolvingSymlinksInPath() }
            guard dirs.count == 3, dirs[0].path == root.resolvingSymlinksInPath().path else {
                throw UserError("此目录已不再是原工作树根目录，请重新关联。")
            }
            let attributes = try FileManager.default.attributesOfItem(atPath: dirs[1].path)
            guard let device = attributes[.systemNumber] as? NSNumber, let inode = attributes[.systemFileNumber] as? NSNumber
            else { throw UserError("无法核实 Git 目录身份。") }
            let data = try await run(root, ["-c", "core.fsmonitor=false", "status", "--porcelain=v2", "--branch",
                                            "--untracked-files=all", "--ignore-submodules=none", "-z"])
            var repo = try Repository.parse(data, at: root)
            repo.worktree = Worktree(gitDirectory: dirs[1], commonDirectory: dirs[2], identity: "\(device)-\(inode)")
            repo.merging = FileManager.default.fileExists(atPath: dirs[1].appendingPathComponent("MERGE_HEAD").path)
            repo.rebasing = FileManager.default.fileExists(atPath: dirs[1].appendingPathComponent("rebase-merge/nextline.json").path)
            if FileManager.default.fileExists(atPath: root.appendingPathComponent(".gitmodules").path),
               let index = try? await entries(repo) {
                repo.uninitializedModules = index.split(separator: 0).compactMap { record in
                    guard record.starts(with: "160000 ".utf8), let tab = record.firstIndex(of: 9),
                          record[record.index(before: tab)] == 48,
                          let path = String(data: record[record.index(after: tab)...], encoding: .utf8) else { return nil }
                    let module = root.appendingPathComponent(path)
                    return module.inside(root) && !FileManager.default.fileExists(atPath: module.appendingPathComponent(".git").path) ? path : nil
                }
            }
            for dir in dirs.dropFirst() where !dir.inside(root) && !repo.externalGitDirectories.contains(dir.path) {
                repo.externalGitDirectories.append(dir.path)
            }
            return repo
        } catch { return Repository(root: root, failure: error.localizedDescription) }
    }

    static func diff(_ repo: Repository, change: Change, staged: Bool, ignoreWhitespace: Bool = false) async throws -> Data {
        if change.untracked {
            let file = repo.root.appendingPathComponent(change.path)
            let attr = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard attr.isRegularFile == true, attr.isSymbolicLink == false, file.inside(repo.root),
                  let bytes = attr.fileSize, bytes <= 1_000_000 else { throw UserError("仅预览 1 MB 内的普通文本文件。") }
            let data = try Data(contentsOf: file)
            guard !data.contains(0), String(data: data, encoding: .utf8) != nil else { throw UserError("二进制内容无法预览。") }
            return Data(data.split(separator: 10, omittingEmptySubsequences: false)
                .map { "+" + String(decoding: $0, as: UTF8.self) }.joined(separator: "\n").utf8)
        }
        return try await run(repo.root, ["diff", "--no-color", "--no-ext-diff", "--no-textconv", "--full-index",
                                          "--src-prefix=a/", "--dst-prefix=b/", "--unified=3", "--submodule=short"] +
            (staged ? ["--cached"] : []) + (ignoreWhitespace ? ["--ignore-all-space"] : []) +
            ["--"] + change.paths(staged: staged), limit: 2_000_000)
    }
}
