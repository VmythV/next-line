import Foundation

struct PushTarget: Equatable, Sendable {
    var remote = ""
    var branch = ""
    var track = false
    var ref: String { "refs/heads/" + branch }
}

struct GitEndpoint: Equatable, Sendable {
    let name: String
    let url: String
    var display: String { Self.redacted(url) }

    static func redactedUserInfo(_ value: String) -> String {
        value.replacingOccurrences(of: #"([a-zA-Z][a-zA-Z0-9+.-]*://)[^/\s]*@"#, with: "$1••••@", options: .regularExpression)
            .replacingOccurrences(of: #"(^|\s)[^/\s:@]+@([^/\s:]+:)"#, with: "$1••••@$2", options: .regularExpression)
    }

    static func redacted(_ value: String) -> String {
        redactedUserInfo(value).replacingOccurrences(of: #"[?#][^\s]+"#, with: "…", options: .regularExpression)
    }

    // Pin the reviewed URL without putting credentials in argv.
    func pin(in env: inout [String: String]) {
        env["GIT_CONFIG_COUNT"] = "4"
        for i in 0..<4 {
            env["GIT_CONFIG_KEY_\(i)"] = "remote.\(name)." + (i < 2 ? "url" : "pushurl")
            env["GIT_CONFIG_VALUE_\(i)"] = i.isMultiple(of: 2) ? "" : url
        }
        env["GIT_ALLOW_PROTOCOL"] = "file:git:ssh:https:http"
    }
}

struct PushReview: Sendable {
    let repo: Repository
    let target: PushTarget
    let endpoint: GitEndpoint
    let tip: String?
    let commits: [String]
    let diverged: Bool

    var blocker: String? {
        if diverged { return "无法快进。请先抓取并比较，再到「拉取与合并」核对来源。" }
        if tip == repo.head && !target.track { return "目标已包含本次提交，无需推送。" }
        return nil
    }
}

enum PushResult: Sendable {
    case confirmed(String)
    case unknown(String)
}

extension Git {
    static func pushOptions(_ repo: Repository) async throws -> (remotes: [String], target: PushTarget) {
        guard repo.head != "(initial)" else { throw UserError("请先完成首次本地提交。") }
        return try await remoteOptions(repo)
    }

    static func remoteOptions(_ repo: Repository) async throws -> (remotes: [String], target: PushTarget) {
        let names = try await text(repo.root, ["remote"]).split(separator: "\n").map(String.init)
        guard !names.isEmpty else { throw UserError("未配置远端。请在该仓库终端添加远端后重新核对。") }
        var target = PushTarget(branch: repo.branch == "(detached)" ? "" : repo.branch)
        if !target.branch.isEmpty {
            let config = try await text(repo.root, ["for-each-ref", "--format=%(upstream:remotename)%00%(upstream:remoteref)",
                                                    "refs/heads/" + repo.branch])
                .trimmed.components(separatedBy: "\0")
            if config.count == 2, names.contains(config[0]), config[1].hasPrefix("refs/heads/") {
                target.remote = config[0]
                target.branch = String(config[1].dropFirst("refs/heads/".count))
            }
        }
        return (names, target)
    }

    private static func pushEndpoint(_ repo: Repository, target: PushTarget) async throws -> GitEndpoint {
        guard !target.remote.isEmpty, !target.remote.hasPrefix("-"), !target.remote.contains("\0"),
              !target.branch.isEmpty, target.branch != "HEAD", !target.branch.hasPrefix("-"),
              !target.branch.hasPrefix("refs/"), !target.branch.contains("\0"),
              !(target.track && repo.branch == "(detached)") else {
            throw UserError("请核对远端和目标分支，分离状态不能设置上游。")
        }
        do { _ = try await run(repo.root, ["check-ref-format", target.ref]) }
        catch { throw UserError("目标分支名无效。") }
        return try await remoteEndpoint(repo, name: target.remote, push: true)
    }

    static func remoteEndpoint(_ repo: Repository, name: String, push: Bool = false) async throws -> GitEndpoint {
        guard !name.isEmpty, !name.hasPrefix("-"), !name.contains("\0"),
              try await text(repo.root, ["remote"]).split(separator: "\n").contains(Substring(name))
        else { throw UserError("请核对仓库的远端名称。") }
        let args = ["remote", "get-url"] + (push ? ["--push"] : []) + ["--all", "--", name]
        let action = push ? "推送" : "抓取"
        let raw = try await text(repo.root, args)
        let urls = raw.components(separatedBy: "\n")
        guard urls.count == 2, urls.last == "", !urls[0].isEmpty, !urls[0].contains("\r") else {
            throw UserError("无法确定唯一\(action)地址，请检查远端是否配置了多个\(action)地址。")
        }
        let endpoint = GitEndpoint(name: name, url: urls[0])
        // Older Git versions and chained URL rewrites can resolve a different destination.
        let queries = push ? [args, ["remote", "get-url", "--all", "--", name]] : [args]
        for query in queries {
            guard try await run(repo.root, query, endpoint: endpoint) == Data(raw.utf8) else {
                throw UserError("Git 无法锁定这个\(action)地址，请检查 Git 版本及地址改写规则。")
            }
        }
        return endpoint
    }

    private static func remoteTip(_ repo: Repository, _ endpoint: GitEndpoint, ref: String) async throws -> String? {
        let data = try await run(repo.root, ["ls-remote", "--refs", "--", endpoint.name, ref], endpoint: endpoint)
        if data.isEmpty { return nil }
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let pair = line.split(separator: "\t")
            if pair.count == 2, pair[1] == ref, pair[0].count == repo.head.count, pair[0].allSatisfy(\.isHexDigit) {
                return String(pair[0])
            }
        }
        throw UserError("无法核实目标分支的提交编号。")
    }

    private static func checkPushSource(_ repo: Repository) async throws {
        let current = try await checked(repo)
        try checkOperation(current)
        guard current.head != "(initial)", current.upstream == repo.upstream,
              !current.changes.contains(where: \.conflict) else {
            throw UserError("请检查本地提交、上游设置和冲突状态后重新预览。")
        }
    }

    static func preparePush(_ repo: Repository, target: PushTarget) async throws -> PushReview {
        try await checkPushSource(repo)
        let endpoint = try await pushEndpoint(repo, target: target)
        let tip = try await remoteTip(repo, endpoint, ref: target.ref)
        var commits = [String]()
        var diverged = false
        if let tip, tip != repo.head {
            do { _ = try await run(repo.root, ["merge-base", "--is-ancestor", tip, repo.head]) }
            catch { try Task.checkCancellation(); diverged = true }
        }
        if !diverged && tip != repo.head {
            let range = tip.map { $0 + ".." + repo.head } ?? repo.head
            let log = try await text(repo.root, ["log", "--no-show-signature", "--format=%h  %s", range, "--"], limit: 32_000_000)
            commits = log.split(separator: "\n").map(String.init)
            guard !commits.isEmpty else { throw UserError("无法确定待推送提交，请重新核对。") }
        }
        return PushReview(repo: repo, target: target, endpoint: endpoint, tip: tip, commits: commits, diverged: diverged)
    }

    static func validatePush(_ review: PushReview) async throws {
        if let issue = review.blocker { throw UserError(issue) }
        let repo = review.repo
        try await checkPushSource(repo)
        guard try await pushEndpoint(repo, target: review.target) == review.endpoint else {
            throw UserError("推送地址已变化，请重新预览。")
        }
        guard try await remoteTip(repo, review.endpoint, ref: review.target.ref) == review.tip else {
            throw UserError("远端分支已变化，未推送。请重新核对并比较。")
        }
        try await checkPushSource(repo)
    }

    static func checkDelivery(_ review: PushReview) async throws -> Bool {
        let repo = review.repo
        guard await status(repo.root).worktree == repo.worktree,
              try await pushEndpoint(repo, target: review.target) == review.endpoint else {
            throw UserError("工作树或推送地址已变化。请在原仓库中核对目标分支。")
        }
        let tip = try await remoteTip(repo, review.endpoint, ref: review.target.ref)
        if tip == repo.head { return true }
        if tip == review.tip { return false }
        throw UserError("目标分支有其他更新，请检查远端历史，勿重复推送。")
    }

    static func push(_ review: PushReview) async throws -> PushResult {
        try await validatePush(review)
        let repo = review.repo, target = review.target
        var failure: Error?
        if review.tip != repo.head {
            do {
                _ = try await run(repo.root, ["-c", "push.autoSetupRemote=false", "-c", "remote.\(target.remote).mirror=false",
                    "push", "--porcelain",
                    "--no-force", "--no-follow-tags", "--no-recurse-submodules", "--",
                    target.remote, repo.head + ":" + target.ref], endpoint: review.endpoint)
            } catch { failure = error }
        }
        let after: String?
        do { after = try await remoteTip(repo, review.endpoint, ref: target.ref) }
        catch { return .unknown("未能核实远端结果，本地提交已保留。请先重新核对远端。") }
        if after != repo.head {
            if let failure { throw failure }
            return .unknown("远端当前提交与目标不同。请先核对远端历史，勿重复推送。")
        }
        if target.track {
            do {
                try await checkPushSource(repo)
                guard try await pushEndpoint(repo, target: target) == review.endpoint else {
                    throw UserError("远端设置已变化。")
                }
                _ = try await run(repo.root, ["branch", "--set-upstream-to=refs/remotes/\(target.remote)/\(target.branch)",
                                             "--", repo.branch])
            } catch { return .confirmed("远端已确认，上游未设置。请检查本地跟踪分支。") }
            return .confirmed("远端已确认，已设置上游")
        }
        return .confirmed(failure == nil ? "推送成功" : "已核实远端包含本次提交")
    }

    static func fetchComparison(_ review: PushReview) async throws -> String {
        let repo = review.repo
        guard let tip = review.tip, review.diverged else { throw UserError("请先重新核对当前远端。") }
        try await checkPushSource(repo)
        guard try await pushEndpoint(repo, target: review.target) == review.endpoint,
              try await remoteTip(repo, review.endpoint, ref: review.target.ref) == tip else {
            throw UserError("远端已变化，请重新核对。")
        }
        _ = try await run(repo.root, ["fetch", "--no-write-fetch-head", "--no-tags", "--no-recurse-submodules",
            "--refmap=", "--", review.target.remote, review.target.ref], endpoint: review.endpoint)
        return try await text(repo.root, ["log", "--left-right", "--no-show-signature", "--format=%m %h  %s",
            repo.head + "..." + tip, "--"])
    }
}
