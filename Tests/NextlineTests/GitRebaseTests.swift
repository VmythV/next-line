import AppKit
import Foundation
import Testing
@testable import Nextline

private func record(_ root: URL, _ name: String, file: String? = nil) async throws {
    let path = file ?? name
    try (name + "\n").write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
    _ = try await Git.run(root, ["add", "--", path])
    _ = try await Git.run(root, ["commit", "-m", name])
}

@Test func rebaseReordersFoldsDropsAndKeepsUserTextLiteral() async throws {
    try await repository { root in
        for name in ["base", "first", "second", "third", "fourth", "fifth", "sixth"] {
            try await record(root, name)
        }
        let repo = await Git.status(root)
        _ = try await Git.run(root, ["update-ref", "refs/remotes/origin/main", "HEAD~6"])
        _ = try await Git.run(root, ["branch", "unrelated", "HEAD~2"])
        let unrelated = try await Git.text(root, ["rev-parse", "unrelated"])
        _ = try await Git.run(root, ["config", "rebase.updateRefs", "true"])
        let candidates = try await Git.rebaseCandidates(repo)
        try #require(candidates.map(\.subject) == ["first", "second", "third", "fourth", "fifth", "sixth"])
        var plan = RebasePlan(branch: repo.branch, commits: candidates)
        #expect(plan.problem != nil)
        plan.move(candidates[1].id, to: 0)
        plan.steps[0].action = .reword
        let title = "#123 中文 ' \" $(touch SHOULD_NOT_RUN) & 标题"
        plan.steps[0].message = title + "\n\n## 第二行\n;也要保留"
        plan.steps[1].action = .squash
        plan.steps[2].action = .fixup
        plan.steps[3].action = .drop
        #expect(plan.problem == nil)
        try await Git.startRebase(repo, plan: plan)
        let after = await Git.status(root)
        #expect(after.branch == "main" && !after.dirty && after.head != repo.head)
        #expect(try await Git.text(root, ["log", "--format=%s", "--reverse"]) == "base\n\(title)\nfifth\nsixth\n")
        let first = try await Git.text(root, ["show", "-s", "--format=%B", "HEAD~2"])
        #expect(first.contains("## 第二行\n;也要保留") && first.contains("first") && !first.contains("third"))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("SHOULD_NOT_RUN").path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("fourth").path))
        #expect(try await Git.text(root, ["rev-parse", "unrelated"]) == unrelated)
        #expect(try await Git.text(root, ["show", "HEAD:third"]) == "third\n")
    }
}

@Test func rebaseRejectsInvalidOrStalePlansAndDirtyFiles() async throws {
    try await repository { root in
        try await record(root, "one")
        try await record(root, "two")
        let repo = await Git.status(root)
        let candidates = try await Git.rebaseCandidates(repo)
        var plan = RebasePlan(branch: repo.branch, commits: candidates)
        try #require(plan.steps.count == 2)
        plan.steps[0].action = .drop
        plan.steps[1].action = .squash
        #expect(plan.problem != nil)
        plan.steps[1].action = .drop
        #expect(plan.problem != nil)
        plan.steps[0].action = .pick
        #expect(plan.problem == nil)
        try "not saved".write(to: root.appendingPathComponent("one"), atomically: true, encoding: .utf8)
        do { try await Git.startRebase(repo, plan: plan); Issue.record("应拒绝未提交的更改") } catch is UserError {}
        #expect(try String(contentsOf: root.appendingPathComponent("one"), encoding: .utf8) == "not saved")
        _ = try await Git.run(root, ["restore", "--", "one"])
        try await record(root, "three")
        do { try await Git.startRebase(repo, plan: plan); Issue.record("应拒绝过期预览") } catch is UserError {}
        let updated = await Git.status(root)
        var rootPlan = RebasePlan(branch: updated.branch, commits: try await Git.rebaseCandidates(updated))
        rootPlan.steps[0].action = .reword
        rootPlan.steps[0].message = "根提交"
        try await Git.startRebase(updated, plan: rootPlan)
        #expect(try await Git.text(root, ["log", "--format=%s", "--reverse"]) == "根提交\ntwo\nthree\n")
    }
}

@Test func rebaseProtectsIgnoredPathsInIntermediateCommits() async throws {
    try await repository { root in
        try await record(root, "secret")
        _ = try await Git.run(root, ["rm", "secret"])
        try await record(root, "secret", file: ".gitignore")
        let repo = await Git.status(root)
        var plan = RebasePlan(branch: repo.branch, commits: try await Git.rebaseCandidates(repo))
        plan.steps[1].action = .squash
        let url = root.appendingPathComponent("secret")
        try "保留本机配置".write(to: url, atomically: true, encoding: .utf8)
        do {
            try await Git.startRebase(repo, plan: plan)
            Issue.record("应保留忽略的文件")
        } catch let error as UserError { #expect(error.message.contains("可能覆盖")) }
        #expect(try String(contentsOf: url, encoding: .utf8) == "保留本机配置")
        #expect(await Git.status(root).head == repo.head)
    }
}

private func conflictingPlan(_ root: URL) async throws -> (Repository, RebasePlan) {
    for value in ["base", "intermediate", "last"] { try await record(root, value, file: "note") }
    let repo = await Git.status(root)
    let candidates = try await Git.rebaseCandidates(repo)
    var plan = RebasePlan(branch: "main", commits: Array(candidates.suffix(2)))
    try #require(plan.steps.count == 2)
    plan.steps[0].action = .drop
    plan.steps[1].action = .reword
    plan.steps[1].message = "冲突已处理"
    return (repo, plan)
}

@Test func rebaseConflictReopensResolvesAndContinues() async throws {
    try await repository { root in
        let (before, plan) = try await conflictingPlan(root)
        await #expect(throws: UserError.self) { try await Git.startRebase(before, plan: plan) }
        let repo = await Git.status(root)
        try #require(repo.rebasing)
        let session = try await Git.mergeSession(repo)
        #expect(session.rebase?.processed == 2)
        #expect(session.rebase?.plan == plan)
        #expect(!session.canContinue)
        await #expect(throws: UserError.self) { try await Git.advanceRebase(session, .resume) }
        let file = try #require(session.conflicts.first)
        let conflict = try await Git.conflict(session, file: file)
        #expect(conflict.local == "base\n" && conflict.incoming == "last\n")
        try await Git.resolve(conflict, result: "解决冲突\n")
        await #expect(throws: UserError.self) { try await Git.advanceRebase(session, .resume) }
        let resolved = try await Git.mergeSession(Git.status(root))
        try await Git.advanceRebase(resolved, .resume)
        let result = await Git.status(root)
        #expect(!result.rebasing && !result.dirty && result.branch == before.branch)
        #expect(try await Git.text(root, ["show", "HEAD:note"]) == "解决冲突\n")
        #expect(try await Git.text(root, ["log", "--format=%s", "--reverse"]) == "base\n冲突已处理\n")
    }
}

@Test func rebaseContinuesWithRemainingStepsAndRejectsChangedBranch() async throws {
    try await repository { root in
        _ = try await conflictingPlan(root)
        try await record(root, "remaining")
        let repo = await Git.status(root)
        var plan = RebasePlan(branch: repo.branch, commits: Array(try await Git.rebaseCandidates(repo).suffix(3)))
        plan.steps[0].action = .drop
        plan.steps[2].action = .reword
        plan.steps[2].message = "#456 剩余提交"
        await #expect(throws: UserError.self) { try await Git.startRebase(repo, plan: plan) }
        let session = try await Git.mergeSession(Git.status(root))
        #expect(session.rebase?.processed == 2)
        _ = try await Git.run(root, ["update-ref", "refs/heads/main", plan.base])
        await #expect(throws: UserError.self) { try await Git.advanceRebase(session, .skip) }
        _ = try await Git.run(root, ["update-ref", "refs/heads/main", repo.head])
        let conflict = try await Git.conflict(session, file: #require(session.conflicts.first))
        try await Git.resolve(conflict, result: "done\n")
        try await Git.advanceRebase(Git.mergeSession(Git.status(root)), .resume)
        #expect(try await Git.text(root, ["log", "--format=%s", "--reverse"]) == "base\nlast\n#456 剩余提交\n")
        #expect(try await Git.text(root, ["show", "HEAD:note"]) == "done\n")
    }
}

@Test func rebaseAbortAndChangedTodoProtection() async throws {
    try await repository { root in
        let (before, plan) = try await conflictingPlan(root)
        await #expect(throws: UserError.self) { try await Git.startRebase(before, plan: plan) }
        let repo = await Git.status(root)
        let session = try await Git.mergeSession(repo)
        let file = try #require(repo.worktree).gitDirectory.appendingPathComponent("rebase-merge/git-rebase-todo")
        let previous = try Data(contentsOf: file)
        try "break\n".write(to: file, atomically: true, encoding: .utf8)
        await #expect(throws: UserError.self) { try await Git.advanceRebase(session, .skip) }
        #expect(await Git.status(root).rebasing)
        try previous.write(to: file)
        try await Git.advanceRebase(session, .abort)
        #expect(await Git.status(root) == before)
        #expect(try String(contentsOf: root.appendingPathComponent("note"), encoding: .utf8) == "last\n")
    }
}

@Test func rebaseSkipAndRemoteTrackingChanges() async throws {
    try await repository { root in
        let (repo, plan) = try await conflictingPlan(root)
        _ = try await Git.run(root, ["update-ref", "refs/remotes/origin/main", repo.head])
        #expect(try await Git.rebaseCandidates(repo).isEmpty)
        await #expect(throws: UserError.self) { try await Git.startRebase(repo, plan: plan) }
        #expect(await Git.status(root) == repo)
        _ = try await Git.run(root, ["update-ref", "-d", "refs/remotes/origin/main"])
        await #expect(throws: UserError.self) { try await Git.startRebase(repo, plan: plan) }
        let session = try await Git.mergeSession(Git.status(root))
        try await Git.advanceRebase(session, .skip)
        let updated = await Git.status(root)
        #expect(updated.head == plan.base && !updated.rebasing && !updated.dirty && updated.branch == repo.branch)
    }
}

@MainActor func exerciseRebase(_ model: Workspace, at root: URL, window: WorkspaceWindow, capture: (String) throws -> Void) async throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try await initializeGitFixture(root)
    let (repo, plan) = try await conflictingPlan(root)
    model.add(root)
    let space = model.selected, git = space.git
    try await waitForCondition { git.activeRepo?.worktree != nil }
    let frame = window.frame
    window.setContentSize(NSSize(width: 820, height: 490))
    space.toggleGit()
    try await waitForCondition { git.focused }
    git.openBrowser(.rebase)
    let browser = try #require(git.browser)
    try await waitForCondition { window.attachedSheet != nil && browser.rebasePlan != nil }
    #expect(browser.rebasePlan?.steps.count == 3)
    browser.rebasePlan = plan
    try await Task.sleep(for: .milliseconds(380))
    try capture("git-rebase-compact")
    browser.reviewingRebase = true
    try await Task.sleep(for: .milliseconds(200))
    try capture("git-rebase-preview")
    browser.perform(git, repo: repo, note: "变基完成") { try await Git.startRebase(repo, plan: plan) }
    try await waitForCondition { !git.busy }
    #expect(git.problem?.contains("变基已暂停") == true)
    try await waitForCondition { browser.sync.session?.rebase != nil && !browser.sync.loading }
    let paused = try #require(browser.sync.session)
    try await Task.sleep(for: .milliseconds(300))
    try capture("git-rebase-paused")
    #expect(git.activeRepo?.rebasing == true)
    let file = try #require(paused.conflicts.first)
    await browser.sync.openConflict(file, in: paused, browser: browser, git: git)
    let conflict = try #require(browser.sync.editing)
    #expect(git.problem == nil)
    try await waitForCondition { window.attachedSheet?.attachedSheet != nil }
    try await Task.sleep(for: .milliseconds(360))
    try capture("git-rebase-conflict")
    browser.sync.resolve(conflict, result: "已核对\n", browser: browser, git: git)
    try await settleBatch(git)
    try await waitForCondition {
        browser.sync.session?.conflicts.isEmpty == true && window.attachedSheet?.attachedSheet == nil
    }
    let resolved = try #require(browser.sync.session)
    browser.perform(git, repo: resolved.repo, note: "变基完成") { try await Git.advanceRebase(resolved, .resume) }
    try await settleBatch(git)
    try #require(git.problem == nil)
    #expect(git.activeRepo?.rebasing == false && git.activeRepo?.branch == "main")
    #expect(try await Git.text(root, ["show", "HEAD:note"]) == "已核对\n")
    git.browser = nil
    try await waitForCondition { window.attachedSheet == nil }
    space.toggleGit()
    window.setFrame(frame, display: true)
}
