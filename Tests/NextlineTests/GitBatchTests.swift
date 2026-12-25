import Foundation
import Testing
@testable import Nextline

func makeNoteKit(_ root: URL) async throws -> [Repository] {
    var repos = [Repository]()
    for (name, branch) in [("app", "feature/export"), ("api", "feat/export-api"), ("docs", "main")] {
        let folder = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await initializeGitFixture(folder)
        if branch != "main" { _ = try await Git.run(folder, ["switch", "-c", branch]) }
        let original = """
        struct Export {
            var title = "导出"
            var format = "Markdown"
            var preserveLinks = true
            var includeImages = false
            var debug = false
        }
        """ + "\n"
        if name == "app" {
            try original.write(to: folder.appendingPathComponent("Export.swift"), atomically: true, encoding: .utf8)
            _ = try await Git.run(folder, ["add", "Export.swift"])
        }
        _ = try await Git.run(folder, ["commit", "--allow-empty", "-m", "开始开发"])
        try await addTestRemote(folder)
        _ = try await Git.run(folder, ["push", "--set-upstream", "origin", branch])
        if name == "api" { _ = try await Git.run(folder, ["commit", "--allow-empty", "-m", "添加导出参数"]) }
        let files = name == "app" ? ["Export.swift"] : name == "api" ? ["ExportAPI.swift", "ExportTests.swift"] : ["README.md"]
        let staged = original.replacingOccurrences(of: "导出", with: "批量导出")
        for file in files {
            try (name == "app" ? staged : file).write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        _ = try await Git.run(folder, ["add", "--"] + files)
        if name == "app" {
            try staged.replacingOccurrences(of: "debug = false", with: "debug = true")
                .write(to: folder.appendingPathComponent(files[0]), atomically: true, encoding: .utf8)
        }
        repos.append(await Git.status(folder))
    }
    return repos
}

@MainActor
func fillDrafts(_ space: Space, _ repos: [Repository]) {
    for (repo, message) in zip(repos, ["增加批量导出入口", "增加导出接口与测试", "整理旧版文档"]) {
        space.project.gitDrafts[repo.draftKey] = message
    }
}

@MainActor
private func withNoteKit(_ body: @MainActor (Space, [Repository]) async throws -> Void) async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: base) }
    let root = base.appendingPathComponent("NoteKit")
    let repos = try await makeNoteKit(root)
    let store = try Storage(directory: base)
    let project = Project(directory: root)
    try store.save(project)
    let space = try Space(project: project, store: store)
    space.git.repositories = repos
    space.git.choose(repos[2])
    space.git.selectedRepos = [repos[0].id, repos[1].id]
    fillDrafts(space, repos)
    try await body(space, repos)
}

@MainActor
func settleBatch(_ git: GitPanelModel) async throws {
    let deadline = ContinuousClock.now + .seconds(12)
    while git.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
    try #require(!git.busy, "Git batch timed out")
    try #require(git.problem == nil, "Git problem: \(git.problem ?? "")")
}

func remoteHead(_ repo: Repository) async throws -> String {
    try await Git.text(repo.root.appendingPathComponent(".git/origin remote.git"),
                       ["rev-parse", "refs/heads/" + repo.branch]).trimmed
}

@Test @MainActor func gitBatchCommitAndPushLeaveUncheckedRepositoryUntouched() async throws {
    try await withNoteKit { space, repos in
        let git = space.git
        let docs = try await Git.prepareCommit(repos[2])
        #expect(git.targets.map(\.id) == repos.prefix(2).map(\.id))
        git.openBatch(.commit)
        try await settleBatch(git)
        let commit = try #require(git.batch)
        #expect(commit.rows.map { $0.commit?.repo.stagedChanges.count } == [1, 2])
        try #require(commit.canExecute(space.project))
        commit.execute(in: space, thenPush: true)
        commit.execute(in: space)
        try await settleBatch(git)
        #expect(commit.completed.count == 2)
        #expect(Set(commit.completed.compactMap { $0.result?.id }).count == 2)
        let code = try await Git.text(repos[0].root, ["show", "HEAD:Export.swift"])
        #expect(code.contains("批量导出") && code.contains("debug = false"))
        #expect(await Git.status(repos[0].root).changes.first?.unstaged == true)
        #expect(space.project.gitDrafts == [repos[2].draftKey: "整理旧版文档"])
        for repo in repos.prefix(2) { #expect(try await remoteHead(repo) != Git.status(repo.root).head) }
        commit.previewPush(git)
        try await settleBatch(git)
        let push = try #require(git.batch)
        #expect(push.rows.map { $0.push?.commits.count } == [1, 2])
        #expect(push.rows.map(\.target.branch) == ["feature/export", "feat/export-api"])
        try #require(push.canExecute(space.project))
        push.execute(in: space)
        try await settleBatch(git)
        #expect(push.completed.count == 2)
        for repo in repos.prefix(2) { #expect(try await remoteHead(repo) == Git.status(repo.root).head) }
        let unchanged = try await Git.prepareCommit(repos[2])
        #expect(unchanged.entries == docs.entries && unchanged.repo == docs.repo)
        #expect(try await remoteHead(repos[2]) == repos[2].head)
        let saved = try #require(space.store.projects().first)
        #expect(saved.gitDrafts == [repos[2].draftKey: "整理旧版文档"])
        #expect(saved.gitSummary == push.summary)
        #expect(git.selectedRepos.isEmpty)
    }
}

@Test @MainActor func gitBatchChecksAllBeforeWritingAndRetriesOnlyFailures() async throws {
    try await withNoteKit { space, repos in
        let git = space.git
        git.openBatch(.commit)
        try await settleBatch(git)
        let batch = try #require(git.batch)
        let api = repos[1].root
        try "later".write(to: api.appendingPathComponent("new"), atomically: true, encoding: .utf8)
        _ = try await Git.run(api, ["add", "new"])
        batch.execute(in: space)
        try await settleBatch(git)
        #expect(batch.phase == .review)
        #expect(batch.rows[1].issue?.contains("new") == true)
        for repo in repos { #expect(await Git.status(repo.root).head == repo.head) }
        batch.prepare(refresh: true)
        try await settleBatch(git)
        try hook("echo rejected >&2\nexit 1", at: repos[0].root)
        batch.execute(in: space)
        try await settleBatch(git)
        #expect(batch.rows.map(\.state) == [.failed, .success])
        #expect(space.project.gitDrafts[repos[0].draftKey] == "增加批量导出入口")
        #expect(space.project.gitDrafts[repos[1].draftKey] == nil)
        let success = await Git.status(api)
        try hook("exit 0", at: repos[0].root)
        git.repositories.removeFirst()
        batch.retry(git)
        #expect(git.batch === batch && git.problem?.contains("解除关联") == true)
        git.repositories.insert(repos[0], at: 0)
        batch.retry(git)
        try await settleBatch(git)
        let retry = try #require(git.batch)
        #expect(retry.rows.map(\.id) == [repos[0].id])
        retry.execute(in: space)
        try await settleBatch(git)
        #expect(retry.completed.count == 1)
        #expect(await Git.status(api).head == success.head)
        #expect(space.project.gitDrafts == [repos[2].draftKey: "整理旧版文档"])
    }
}

@Test @MainActor func gitBatchStopDoesNotRollBackStartedRepository() async throws {
    try await withNoteKit { space, repos in
        let git = space.git
        git.openBatch(.commit)
        try await settleBatch(git)
        let batch = try #require(git.batch)
        batch.execute(in: space)
        let deadline = ContinuousClock.now + .seconds(5)
        while batch.rows[0].state != .working && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(batch.rows[0].state == .working)
        batch.stop = true
        git.pause()
        #expect(git.selectedRepos.isEmpty && git.batch == nil)
        try await settleBatch(git)
        #expect(batch.rows.map(\.state) == [.success, .skipped])
        #expect(git.lastBatch === batch && git.batch == nil)
        #expect(await Git.status(repos[0].root).head != repos[0].head)
        for repo in repos.dropFirst() { #expect(await Git.status(repo.root).head == repo.head) }
    }
}

func advanceSiblingOnPush(_ first: Repository, sibling: Repository) async throws {
    let remote = sibling.root.appendingPathComponent(".git/origin remote.git")
    let ref = "refs/heads/" + sibling.branch
    let tip = try await remoteHead(sibling)
    let incoming = try await Git.text(remote, ["-c", "user.name=Another", "-c", "user.email=other@example.invalid",
        "commit-tree", tip + "^{tree}", "-p", tip, "-m", "远端新提交"]).trimmed
    try hook("env -i PATH=/usr/bin:/bin /usr/bin/git --git-dir='../\(sibling.root.lastPathComponent)/.git/origin remote.git' update-ref \(ref) \(incoming)",
             at: first.root, name: "pre-push")
}

@Test @MainActor func gitBatchRemoteDivergenceFetchAndRetryOnlyRejectedRepo() async throws {
    try await withNoteKit { space, repos in
        let git = space.git
        git.openBatch(.commit)
        try await settleBatch(git)
        let commit = try #require(git.batch)
        commit.execute(in: space, thenPush: true)
        try await settleBatch(git)
        commit.previewPush(git)
        try await settleBatch(git)
        let batch = try #require(git.batch)
        let api = repos[1]
        let local = await Git.status(api.root)
        try await advanceSiblingOnPush(repos[0], sibling: api)
        batch.execute(in: space)
        try await settleBatch(git)
        #expect(batch.rows.map(\.state) == [.success, .failed])
        let pushed = try await remoteHead(repos[0])
        #expect(pushed == (await Git.status(repos[0].root)).head)
        #expect(await Git.status(api.root).head == local.head)
        #expect(try await remoteHead(api) != local.head)
        #expect(batch.summary.contains("失败 1 个"))
        batch.retry(git)
        try await settleBatch(git)
        let retry = try #require(git.batch)
        #expect(retry.rows.map(\.id) == [api.id])
        let row = try #require(retry.rows.first)
        try #require(row.push?.diverged == true)
        #expect(!retry.canExecute(space.project))
        let remote = try await remoteHead(api)
        retry.compare(row, git: git)
        try await settleBatch(git)
        #expect(row.comparison?.contains("远端新提交") == true)
        #expect(row.comparison?.contains("增加导出接口与测试") == true)
        #expect(await Git.status(api.root).head == local.head)
        _ = try await Git.run(api.root, ["merge", "--no-edit", remote])
        retry.prepare(refresh: true)
        try await settleBatch(git)
        try #require(retry.canExecute(space.project))
        retry.execute(in: space)
        try await settleBatch(git)
        #expect(retry.rows.first?.state == .success)
        #expect(try await remoteHead(api) == Git.status(api.root).head)
        #expect(try await remoteHead(repos[0]) == pushed)
        #expect(try await remoteHead(repos[2]) == repos[2].head)
    }
}

@Test @MainActor func gitBatchInterruptedPushRequiresRemoteCheck() async throws {
    try await withNoteKit { space, repos in
        let git = space.git
        let repo = repos[1]
        let before = try await remoteHead(repo)
        git.selectedRepos = [repo.id]
        git.openBatch(.push)
        try await settleBatch(git)
        let push = try #require(git.batch)
        try hook("mv '.git/origin remote.git' .git/offline.git\nexit 1", at: repo.root, name: "pre-push")
        push.execute(in: space)
        try await settleBatch(git)
        #expect(push.retryable.isEmpty)
        #expect(push.uncertain.map(\.id) == [repo.id])
        push.retry(git)
        #expect(git.batch === push)
        push.verifyUnknown(in: space)
        try await settleBatch(git)
        #expect(push.retryable.isEmpty)
        try FileManager.default.moveItem(at: repo.root.appendingPathComponent(".git/offline.git"),
                                         to: repo.root.appendingPathComponent(".git/origin remote.git"))
        try hook("exit 0", at: repo.root, name: "pre-push")
        push.verifyUnknown(in: space)
        try await settleBatch(git)
        #expect(push.retryable.map(\.id) == [repo.id])
        push.retry(git)
        try await settleBatch(git)
        let retry = try #require(git.batch)
        try #require(retry.phase == .review && retry.canExecute(space.project))
        #expect(try await remoteHead(repo) == before)
        retry.execute(in: space)
        try await settleBatch(git)
        #expect(try await remoteHead(repo) == repo.head)
    }
}

@Test @MainActor func gitBatchFetchIsScopedAndRetainsOfflineTime() async throws {
    try await withNoteKit { space, repos in
        let git = space.git, app = repos[0], api = repos[1], docs = repos[2]
        let drafts = space.project.gitDrafts
        let before = try await Git.prepareCommit(app)
        let remote = app.root.appendingPathComponent(".git/origin remote.git")
        _ = try await Git.run(remote, ["branch", "incoming", app.head])
        _ = try await Git.run(app.root, ["remote", "set-url", "--push", "origin", "/invalid/push-only"])
        git.openBatch(.fetch)
        try await settleBatch(git)
        let batch = try #require(git.batch)
        #expect(batch.rows.map(\.id) == [app.id, api.id])
        #expect(batch.rows.first?.fetch?.url == remote.path)
        try #require(batch.canExecute(space.project))
        batch.execute(in: space)
        try await settleBatch(git)
        #expect(batch.completed.count == 2)
        #expect(try await Git.text(app.root, ["rev-parse", "refs/remotes/origin/incoming"]).trimmed == app.head)
        #expect(try await Git.prepareCommit(app).entries == before.entries)
        #expect(await Git.status(app.root) == app)
        #expect(await Git.status(docs.root) == docs)
        #expect(space.project.gitDrafts == drafts && space.project.lastFetch(docs) == nil)
        let stamp = try #require(space.project.lastFetch(app))
        #expect(stamp.success != nil && !stamp.failed)
        #expect(git.selectedRepos == [app.id, api.id])
        _ = try await Git.run(app.root, ["remote", "set-url", "origin", remote.path + ".offline"])
        git.openBatch(.fetch)
        try await settleBatch(git)
        let next = try #require(git.batch)
        next.execute(in: space)
        git.pause()
        try await settleBatch(git)
        #expect(git.batch == nil && git.lastBatch === next)
        #expect(next.completed.map(\.id) == [api.id] && next.retryable.map(\.id) == [app.id])
        let saved = try #require(try space.store.projects().first { $0.id == space.id })
        #expect(saved.lastFetch(app)?.success == stamp.success && saved.lastFetch(app)?.failed == true)
        #expect(saved.gitDrafts == drafts)
        _ = try await Git.run(app.root, ["remote", "set-url", "origin", remote.path])
        next.retry(git)
        try await settleBatch(git)
        let retry = try #require(git.batch)
        #expect(retry.rows.map(\.id) == [app.id])
        retry.execute(in: space)
        try await settleBatch(git)
        #expect(space.project.lastFetch(app)?.failed == false)
    }
}

@Test @MainActor func gitBatchRejectsRelatedWorktreesAndSubmodulePairs() async throws {
    try await withNoteKit { space, repos in
        let git = space.git
        let parent = repos[0]
        let sibling = parent.root.deletingLastPathComponent().appendingPathComponent("linked")
        _ = try await Git.run(parent.root, ["worktree", "add", "-b", "linked", sibling.path])
        let linked = await Git.status(sibling)
        git.repositories.append(linked)
        git.selectedRepos = [parent.id, linked.id]
        git.openBatch(.commit)
        try await settleBatch(git)
        #expect(git.batch?.scopeProblem?.contains("工作树") == true)
        let child = parent.root.appendingPathComponent("module")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        try await initializeGitFixture(child)
        _ = try await Git.run(child, ["commit", "--allow-empty", "-m", "module"])
        _ = try await Git.run(parent.root, ["add", "module"])
        let sub = await Git.status(child)
        git.repositories.append(sub)
        git.selectedRepos = [parent.id, sub.id]
        git.openBatch(.commit)
        try await settleBatch(git)
        let batch = try #require(git.batch)
        #expect(batch.scopeProblem?.contains("子模块") == true)
        batch.remove(batch.rows[1])
        #expect(batch.scopeProblem == nil)
        #expect(batch.canExecute(space.project))
    }
}

@Test @MainActor func gitBatchFirstPushMustChooseItsDestination() async throws {
    try await withNoteKit { space, repos in
        let git = space.git
        let api = repos[1]
        _ = try await Git.run(api.root, ["branch", "--unset-upstream"])
        git.update(await Git.status(api.root))
        git.selectedRepos = [api.id]
        git.openBatch(.push)
        try await settleBatch(git)
        let push = try #require(git.batch)
        let row = try #require(push.rows.first)
        #expect(row.target.remote.isEmpty)
        #expect(!push.canExecute(space.project))
        row.target.remote = "origin"
        row.target.branch = "delivery"
        row.target.track = true
        #expect(!push.canExecute(space.project))
        push.prepare(refresh: true)
        try await settleBatch(git)
        try #require(push.canExecute(space.project))
        row.target.branch = "renamed"
        #expect(row.push == nil && !push.canExecute(space.project))
        push.prepare(refresh: true)
        try await settleBatch(git)
        push.execute(in: space)
        try await settleBatch(git)
        #expect(push.completed.count == 1)
        #expect(await Git.status(api.root).upstream == "origin/renamed")
        let refs = try await Git.text(api.root, ["ls-remote", "--heads", "origin"])
        #expect(refs.contains("refs/heads/renamed") && !refs.contains("refs/heads/delivery"))
    }
}
