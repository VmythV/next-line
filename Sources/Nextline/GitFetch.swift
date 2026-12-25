import Foundation

struct FetchStamp: Codable, Equatable, Sendable {
    let remote: String
    var success: Date?
    var failed = false

    var summary: String {
        let time = success?.formatted(date: .abbreviated, time: .shortened)
        let last = time.map { "上次抓取 " + $0 } ?? "暂无成功记录"
        return failed ? last + " · 可能已过期" : last
    }
}

extension Project {
    func lastFetch(_ repo: Repository, remote: String? = nil) -> FetchStamp? {
        guard let directory = repo.worktree?.commonDirectory.path, let gitFetches else { return nil }
        if let remote { return gitFetches[directory + "\0" + remote] }
        return gitFetches.filter { key, stamp in
            key.hasPrefix(directory + "\0") && (repo.upstream.isEmpty || repo.upstream.hasPrefix(stamp.remote + "/"))
        }.values.max { ($0.success ?? .distantPast) < ($1.success ?? .distantPast) }
    }
}

extension Space {
    func fetch(_ repo: Repository, from endpoint: GitEndpoint, requiring branch: String? = nil) async throws {
        guard let tree = repo.worktree else { throw UserError("请刷新仓库后重试。") }
        var stamp = project.lastFetch(repo, remote: endpoint.name) ?? FetchStamp(remote: endpoint.name)
        defer {
            if project.gitFetches == nil { project.gitFetches = [:] }
            project.gitFetches?[tree.commonDirectory.path + "\0" + endpoint.name] = stamp
            saveProject()
        }
        stamp.failed = true
        try await Git.fetch(repo, from: endpoint, requiring: branch)
        stamp.success = Date()
        stamp.failed = false
    }
}

extension Git {
    static func fetch(_ repo: Repository, from endpoint: GitEndpoint, requiring branch: String? = nil) async throws {
        _ = try await checked(repo)
        let name = endpoint.name
        guard try await remoteEndpoint(repo, name: name) == endpoint else {
            throw UserError("抓取地址已变化，请重新核对。")
        }
        _ = try await run(repo.root, ["check-ref-format", "refs/remotes/" + name + "/check"])
        // Ignore user refspecs that could map a fetch to local branches, tags or other remotes.
        var args = ["fetch", "--atomic", "--no-write-fetch-head", "--no-tags", "--no-prune",
                    "--no-recurse-submodules", "--refmap=", "--", name, "+refs/heads/*:refs/remotes/\(name)/*"]
        if let branch {
            let ref = "refs/heads/" + branch
            guard !branch.contains("\0") else { throw UserError("上游分支名称无效。") }
            _ = try await run(repo.root, ["check-ref-format", ref])
            // The wildcard alone also succeeds when the upstream branch no longer exists.
            args.append(ref)
        }
        _ = try await run(repo.root, args, endpoint: endpoint)
    }
}
