import Foundation

struct RebaseStep: Codable, Equatable, Identifiable, Sendable {
    enum Action: String, Codable, CaseIterable, Sendable {
        case pick, reword, squash, fixup, drop
        var title: String {
            switch self {
            case .pick: "保留"
            case .reword: "改写说明"
            case .squash: "合并到上一条"
            case .fixup: "合并并舍弃说明"
            case .drop: "丢弃"
            }
        }
    }
    let id: String
    let parent: String
    let subject: String
    var message: String
    var action: Action = .pick
    var line: String { action.rawValue + " " + id }
}

struct RebasePlan: Codable, Equatable, Sendable {
    let branch: String
    let original: [String]
    let base: String
    var steps: [RebaseStep]

    init(branch: String, commits: [RebaseStep]) {
        self.branch = branch
        original = commits.map(\.id)
        base = commits.first?.parent ?? ""
        steps = commits
    }

    var problem: String? {
        guard (1...60).contains(original.count), steps.count == original.count,
              Set(steps.map(\.id)) == Set(original), Set(original).count == original.count,
              original.allSatisfy({ [40, 64].contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isHexDigit } }) else {
            return "提交范围已改变，请重新选择。"
        }
        guard let first = steps.first(where: { $0.action != .drop }) else { return "至少保留一条提交。" }
        guard first.action != .squash && first.action != .fixup else { return "第一条保留的提交不能合并到上一条。" }
        if steps.contains(where: { $0.action == .reword && ($0.message.trimmed.isEmpty || $0.message.contains("\0")) }) {
            return "请填写有效的提交说明。"
        }
        if steps.map(\.id) == original && steps.allSatisfy({ $0.action == .pick }) { return "调整顺序或更改操作后即可预览。" }
        return nil
    }

    mutating func move(_ id: String, to index: Int) {
        guard let old = steps.firstIndex(where: { $0.id == id }), steps.indices.contains(index), old != index else { return }
        steps.insert(steps.remove(at: old), at: index)
    }
}

// Git invokes both editors through a shell. Only fixed scripts run. Commit text stays in private files.
struct RebaseEditors: Sendable {
    let state: URL
    let comment: String
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    func configure(_ env: inout [String: String]) {
        env["NEXTLINE_EDITORS"] = directory.path
        env["NEXTLINE_REBASE"] = state.path
        env["NEXTLINE_COMMENT"] = comment
        env["GIT_SEQUENCE_EDITOR"] = #"/bin/sh "$NEXTLINE_EDITORS/sequence""#
        env["GIT_EDITOR"] = #"/bin/sh "$NEXTLINE_EDITORS/message""#
    }

    func prepare(_ plan: RebasePlan) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        func write(_ name: String, _ value: String) throws {
            try value.write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let data = try JSONEncoder().encode(plan)
        guard data.count <= 16_000_000 else { throw UserError("提交说明过长，请缩小变基范围。") }
        try data.write(to: directory.appendingPathComponent("plan.json"))
        try write("expected", plan.original.joined(separator: "\n") + "\n")
        try write("todo", plan.steps.map(\.line).joined(separator: "\n") + "\n")
        for step in plan.steps where step.action == .reword { try write(step.id, step.message + "\n") }
        try write("sequence", #"""
        set -eu
        /usr/bin/awk '/^pick / {print $2; next} /^$/ || substr($0,1,1)==ENVIRON["NEXTLINE_COMMENT"] {next} {exit 1}' "$1" > "$NEXTLINE_EDITORS/found"
        /usr/bin/cmp -s "$NEXTLINE_EDITORS/expected" "$NEXTLINE_EDITORS/found"
        /bin/cp "$NEXTLINE_EDITORS/plan.json" "$NEXTLINE_REBASE/nextline.json"
        /bin/cat "$NEXTLINE_EDITORS/todo" > "$1"
        """#)
        try write("message", #"""
        set -eu
        last=$(/usr/bin/tail -n 1 "$NEXTLINE_REBASE/done")
        case "$last" in
            "reword "*)
                oid=${last#reword }
                case "$oid" in ""|*[!a-f0-9]*) exit 1 ;; esac
                /bin/cat "$NEXTLINE_EDITORS/$oid" > "$1"
                ;;
        esac
        """#)
    }
}

struct RebaseProgress: Sendable, Equatable {
    let plan: RebasePlan
    let processed: Int
}

extension Git {
    static func rebaseCandidates(_ repo: Repository) async throws -> [RebaseStep] {
        let current = try await editable(repo)
        guard current.branch != "(detached)", current.head != "(initial)" else {
            throw UserError("请先切换到已有提交的本地分支。")
        }
        let data = try await run(repo.root, ["log", "--first-parent", "--no-show-signature", "--no-notes", "-z",
            "--max-count=60", "--format=%H%x00%P%x00%s%x00%B", current.head, "--not", "--remotes", "--"], limit: 4_000_000)
        var steps = [RebaseStep]()
        for row in try records(data, fields: 4) {
            guard !row[1].contains(" ") else { break }
            if row[1].isEmpty, try await text(repo.root, ["rev-parse", "--is-shallow-repository"]).trimmed == "true" { break }
            steps.append(RebaseStep(id: row[0], parent: row[1], subject: row[2],
                                    message: row[3].trimmingCharacters(in: .newlines)))
        }
        return steps.reversed()
    }

    static func startRebase(_ repo: Repository, plan: RebasePlan) async throws {
        if let problem = plan.problem { throw UserError(problem) }
        let eligible = try await rebaseCandidates(repo).suffix(plan.original.count)
        guard plan.branch == repo.branch, plan.original.last == repo.head, eligible.first?.parent == plan.base,
              eligible.map(\.id) == plan.original else { throw UserError("分支或提交范围已变化，请重新核对。") }
        // Commits can temporarily restore deleted paths before deleting them again.
        let deleted = try await run(repo.root, ["diff-tree", "--stdin", "--no-commit-id", "-r", "--no-renames",
                                               "--diff-filter=D", "--name-only", "-z"],
                                    input: Data((plan.original.joined(separator: "\n") + "\n").utf8))
        let flags = try await run(repo.root, ["ls-files", "-v", "-z"]).split(separator: 0)
        guard flags.allSatisfy({ $0.first == UInt8(ascii: "H") }) else {
            throw UserError("工作树中有跳过检查的文件，请先在终端核对。")
        }
        let tracked = Set(flags.map { $0.dropFirst(2) })
        try protectLocalFiles(deleted.split(separator: 0).filter { !tracked.contains($0) }, in: repo.root, action: "变基")
        let current = try await editable(repo)
        guard !current.dirty else { throw UserError("请先提交或搁置改动，包括未跟踪文件。") }
        try await runRebase(current, plan: plan, args: ["-i", "--no-autostash", "--no-autosquash", "--no-update-refs",
            "--no-rebase-merges", "--no-fork-point", "--keep-empty", "--reapply-cherry-picks",
            plan.base.isEmpty ? "--root" : plan.base])
    }

    private static func runRebase(_ repo: Repository, plan: RebasePlan, args: [String]) async throws {
        guard let tree = repo.worktree else { throw UserError("工作树不可用。") }
        // Keep issue numbers and Markdown headings even when Git strips its squash instructions.
        let prefixes = Set(plan.steps.flatMap { $0.message.utf8.split(separator: 10).compactMap(\.first) })
        guard let byte = "#;!%^|~@&$".utf8.first(where: { !prefixes.contains($0) }) else {
            throw UserError("无法区分提交正文和 Git 注释，请缩小变基范围。")
        }
        let driver = RebaseEditors(state: tree.gitDirectory.appendingPathComponent("rebase-merge"),
                                   comment: String(UnicodeScalar(byte)))
        defer { try? FileManager.default.removeItem(at: driver.directory) }
        try driver.prepare(plan)
        do {
            _ = try await run(repo.root, ["-c", "core.abbrev=\(repo.head.count)", "-c", "core.commentChar=\(driver.comment)",
                "-c", "commit.cleanup=strip", "-c", "rerere.autoupdate=false",
                "-c", "rebase.abbreviateCommands=false", "-c", "rebase.instructionFormat=%s",
                "-c", "submodule.recurse=false", "-c", "rebase.updateRefs=false", "rebase"] + args, rebase: driver)
        } catch {
            let after = await status(repo.root)
            if after.rebasing && after.changes.contains(where: \.conflict) {
                throw UserError("变基已暂停。请解决冲突，再继续或中止变基。")
            }
            throw error
        }
        let after = await status(repo.root)
        guard after.worktree == tree, after.branch == plan.branch, !after.rebasing,
              args != ["--abort"] || after.head == plan.original.last else {
            throw UserError("无法核实变基结果，请先查看分支历史。")
        }
    }
}

enum RebaseCommand: String, Sendable {
    case resume = "--continue", skip = "--skip", abort = "--abort"
    var title: String {
        switch self {
        case .resume: "继续变基"
        case .skip: "跳过当前提交"
        case .abort: "中止变基"
        }
    }
}

extension Git {
    static func rebaseProgress(_ repo: Repository) throws -> RebaseProgress? {
        guard repo.rebasing, let tree = repo.worktree else { return nil }
        let directory = tree.gitDirectory.appendingPathComponent("rebase-merge")
        let invalid = UserError("变基计划或进度已在外部改变，请在原工作树的终端核对。")
        func read(_ name: String) throws -> Data {
            let url = directory.appendingPathComponent(name)
            let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink == false,
                  let size = info.fileSize, size <= 16_000_000 else { throw invalid }
            return try Data(contentsOf: url)
        }
        func text(_ name: String) throws -> String {
            guard let result = String(data: try read(name), encoding: .utf8) else { throw invalid }
            return result.trimmed
        }
        let plan = try JSONDecoder().decode(RebasePlan.self, from: read("nextline.json"))
        let done = try text("done").split(separator: "\n").map(String.init)
        let remaining = try text("git-rebase-todo").split(separator: "\n").map(String.init)
        guard !repo.merging, repo.branch == "(detached)", plan.problem == nil,
              try text("head-name") == "refs/heads/" + plan.branch,
              try text("orig-head") == plan.original.last,
              try plan.base.isEmpty || text("onto") == plan.base,
              !done.isEmpty, done + remaining == plan.steps.map(\.line),
              !FileManager.default.fileExists(atPath: directory.appendingPathComponent("update-refs").path) else { throw invalid }
        return RebaseProgress(plan: plan, processed: done.count)
    }

    static func advanceRebase(_ session: MergeSession, _ command: RebaseCommand) async throws {
        guard let progress = session.rebase else { throw UserError("找不到可继续的 Nextline 变基。") }
        let repo = session.repo
        if command == .resume {
            guard session.conflicts.isEmpty, !repo.changes.contains(where: { $0.unstaged || $0.untracked }) else {
                throw UserError("请先解决冲突并核对已暂存的文件。")
            }
        }
        let original = try await text(repo.root, ["show-ref", "--verify", "--hash", "--", "refs/heads/" + progress.plan.branch])
        guard original.trimmed == progress.plan.original.last else { throw UserError("原分支已改变，请在终端中检查。") }
        try await validateSession(session)
        try await runRebase(repo, plan: progress.plan, args: [command.rawValue])
    }
}
