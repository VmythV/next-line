import Foundation
import Testing
@testable import Nextline

@discardableResult
func addTestRemote(_ root: URL, name: String = "origin") async throws -> URL {
    let remote = root.appendingPathComponent(".git/\(name) remote.git")
    _ = try await Git.run(root, ["init", "--template=", "--bare", "-b", "main", remote.path])
    _ = try await Git.run(root, ["remote", "add", name, remote.path])
    return remote
}

@Test func gitPushExplicitDestinationAndHistory() async throws {
    try await repository { root in
        let remote = try await addTestRemote(root)
        await #expect(throws: UserError.self) { try await Git.pushOptions(await Git.status(root)) }
        for message in ["earlier", "latest"] {
            _ = try await Git.run(root, ["commit", "--allow-empty", "-m", message])
        }
        _ = try await Git.run(root, ["tag", "-a", "v1", "-m", "local tag"])
        _ = try await Git.run(root, ["config", "--local", "push.followTags", "true"])
        _ = try await Git.run(root, ["config", "--local", "remote.origin.mirror", "true"])
        _ = try await Git.run(root, ["config", "--local", "remote.origin.push", "+refs/heads/*:refs/heads/*"])
        let repo = await Git.status(root)
        let options = try await Git.pushOptions(repo)
        #expect(options.remotes == ["origin"])
        #expect(options.target.remote.isEmpty)
        let target = PushTarget(remote: "origin", branch: "feature/导出", track: true)
        let review = try await Git.preparePush(repo, target: target)
        #expect(try await Git.checkDelivery(review) == false)
        #expect(review.tip == nil)
        #expect(review.commits.count == 2)
        #expect(review.commits.last?.contains("earlier") == true)
        #expect(try await Git.text(remote, ["for-each-ref"]).isEmpty)
        guard case .confirmed = try await Git.push(review) else { Issue.record("Expected confirmed push"); return }
        #expect(try await Git.checkDelivery(review))
        #expect(try await Git.text(remote, ["for-each-ref", "--format=%(refname)"]).trimmed == target.ref)
        #expect(try await Git.text(remote, ["rev-parse", target.ref]).trimmed == repo.head)
        let tracked = await Git.status(root)
        #expect(tracked.upstream == "origin/" + target.branch)
        #expect(try await Git.pushOptions(tracked).target.branch == target.branch)
        #expect(try await Git.preparePush(tracked, target: PushTarget(remote: "origin", branch: target.branch)).blocker != nil)
        _ = try await Git.run(root, ["commit", "--allow-empty", "-m", "again"])
        let next = try await Git.preparePush(await Git.status(root), target: target)
        #expect(next.commits.count == 1)
        #expect(next.tip == repo.head)
        _ = try await Git.run(root, ["commit", "--allow-empty", "-m", "after preview"])
        await #expect(throws: UserError.self) { try await Git.push(next) }
        #expect(try await Git.text(remote, ["rev-parse", target.ref]).trimmed == repo.head)
    }
}

@Test func gitPushRetargetingAndSensitiveAddresses() async throws {
    #expect(GitEndpoint.redacted("https://alice:p%40ss@host/repo?token=secret#key") == "https://••••@host/repo…")
    #expect(GitEndpoint.redacted("ssh://user:secret@host/path") == "ssh://••••@host/path")
    try await repository { root in
        let read = try await addTestRemote(root)
        let write = try await addTestRemote(root, name: "other")
        _ = try await Git.run(root, ["commit", "--allow-empty", "-m", "initial"])
        let repo = await Git.status(root)
        for branch in ["", "--all", "a:b", "foo..bar", "refs/tags/v1", "new\nref", "@{-1}"] {
            await #expect(throws: UserError.self) {
                try await Git.preparePush(repo, target: PushTarget(remote: "origin", branch: branch))
            }
        }
        let target = PushTarget(remote: "origin", branch: "main")
        let old = try await Git.preparePush(repo, target: target)
        _ = try await Git.run(root, ["remote", "set-url", "--push", "origin", write.path])
        await #expect(throws: UserError.self) { try await Git.checkDelivery(old) }
        await #expect(throws: UserError.self) { try await Git.push(old) }
        let new = try await Git.preparePush(repo, target: target)
        #expect(new.endpoint.display == write.path)
        _ = try await Git.push(new)
        #expect(try await Git.text(read, ["for-each-ref"]).isEmpty)
        #expect(try await Git.text(write, ["rev-parse", target.ref]).trimmed == repo.head)
        #expect(await Git.status(root).upstream.isEmpty)
        _ = try await Git.run(root, ["remote", "set-url", "--add", "--push", "origin", read.path])
        await #expect(throws: UserError.self) { try await Git.preparePush(repo, target: target) }
    }
}

@Test func gitPushSendsOnlyReviewedIDWhenBranchAdvancesDuringHook() async throws {
    try await repository { root in
        let remote = try await addTestRemote(root)
        _ = try await Git.run(root, ["commit", "--allow-empty", "-m", "selected"])
        let review = try await Git.preparePush(await Git.status(root), target: PushTarget(remote: "origin", branch: "main"))
        try hook("/usr/bin/git commit -q --allow-empty -m later", at: root, name: "pre-push")
        _ = try await Git.push(review)
        #expect(await Git.status(root).head != review.repo.head)
        #expect(try await Git.text(remote, ["rev-parse", "refs/heads/main"]).trimmed == review.repo.head)
    }
}
