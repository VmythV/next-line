import Foundation
import Testing
@testable import Nextline

func makeIncoming(_ root: URL, diverge: Bool = true, path: String = "Export.swift") async throws -> Repository {
    let remote = try await addTestRemote(root)
    let file = root.appendingPathComponent(path)
    let base = """
    struct ExportOptions {
        var folder = "Notes"
        var format = "Markdown"
        var preserveLinks = true
        var includeDrafts = false
        var useSubfolders = true
        var width = 640
    }
    """ + "\n"
    try base.write(to: file, atomically: true, encoding: .utf8)
    _ = try await Git.run(root, ["add", "--", path])
    _ = try await Git.run(root, ["commit", "-m", "初始化导出选项"])
    _ = try await Git.run(root, ["push", "-u", "origin", "main"])
    _ = try await Git.run(root, ["switch", "-c", "feature/archive"])
    try base.replacingOccurrences(of: "Notes", with: "Archive").replacingOccurrences(of: "640", with: "1280")
        .write(to: file, atomically: true, encoding: .utf8)
    _ = try await Git.run(root, ["commit", "-am", "调整归档路径和导出宽度"])
    _ = try await Git.run(root, ["push", remote.path, "HEAD:refs/heads/main"])
    _ = try await Git.run(root, ["switch", "main"])
    if diverge {
        try base.replacingOccurrences(of: "Notes", with: "Documents").replacingOccurrences(of: "640", with: "960")
            .write(to: file, atomically: true, encoding: .utf8)
        _ = try await Git.run(root, ["commit", "-am", "设置文档目录和默认宽度"])
    }
    _ = try await Git.run(root, ["config", "pull.rebase", "true"])
    _ = try await Git.run(root, ["config", "merge.autoStash", "true"])
    return await Git.status(root)
}

private func fetchAndReview(_ repo: Repository) async throws -> MergeReview {
    let source = try await Git.pullSource(repo)
    try await Git.fetch(repo, from: source.endpoint, requiring: source.branch)
    return try await Git.prepareMerge(repo, ref: source.ref, upstream: source)
}

@Test func gitSyncFastForwardPinnedAndMissingRemote() async throws {
    try await repository { root in
        let before = try await makeIncoming(root, diverge: false)
        #expect(before.trackingKnown && before.behind == 0)
        let review = try await fetchAndReview(before)
        #expect(review.ahead == 0 && review.behind == 1)
        #expect(review.repo.head == before.head && review.repo.behind == 1)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".git/FETCH_HEAD").path))
        let finished = try await Git.startMerge(review)
        #expect(finished.head == review.source.tip.oid && !finished.dirty && !finished.merging)
        await #expect(throws: UserError.self) { try await Git.startMerge(review) }
        let remote = root.appendingPathComponent(".git/origin remote.git")
        _ = try await Git.run(remote, ["update-ref", "-d", "refs/heads/main"])
        await #expect(throws: UserError.self) { try await fetchAndReview(finished) }
        #expect(await Git.status(root) == finished)
    }
}

@Test func gitSyncDivergenceBlocksThenResolvesTwoBlocks() async throws {
    try await repository { root in
        let path = "-冲突\n选项.swift"
        let before = try await makeIncoming(root, path: path)
        let review = try await fetchAndReview(before)
        #expect(review.diverged && review.ahead == 1 && review.behind == 1)
        await #expect(throws: UserError.self) { try await Git.startMerge(review) }
        #expect(await Git.status(root) == review.repo)
        let merging = try await Git.startMerge(review, allowDivergence: true)
        #expect(merging.merging && merging.head == before.head)
        let session = try await Git.mergeSession(merging)
        #expect(session.conflicts.map(\.path) == [path] && !session.canContinue)
        await #expect(throws: UserError.self) { try await Git.continueMerge(session, message: "未解决") }
        let file = try #require(session.conflicts.first)
        let conflict = try await Git.conflict(session, file: file)
        var result = conflict.initial
        let scan = ConflictBlock.scan(result, width: conflict.width)
        try #require(scan.blocks.count == 2)
        #expect(scan.blocks[0].base?.contains("Notes") == true)
        #expect(scan.blocks[0].local.contains("Documents") && scan.blocks[0].incoming.contains("Archive"))
        let second = scan.blocks[1]
        result.replaceSubrange(second.range, with: second.incoming)
        let incomplete = result
        await #expect(throws: UserError.self) { try await Git.resolve(conflict, result: incomplete) }
        let first = try #require(ConflictBlock.scan(result, width: conflict.width).blocks.first)
        result.replaceSubrange(first.range, with: first.local)
        result = result.replacingOccurrences(of: "Markdown", with: "Markdown + HTML")
        try await Git.resolve(conflict, result: result)
        let resolved = try await Git.mergeSession(merging)
        #expect(resolved.canContinue && resolved.conflicts.isEmpty)
        let id = try await Git.continueMerge(resolved, message: "保留文档目录并提高导出宽度")
        let after = await Git.status(root)
        #expect(after.head == id && !after.dirty && !after.merging)
        let expected = before.head + " " + review.source.tip.oid
        #expect(try await Git.text(root, ["log", "-1", "--format=%P"]).trimmed == expected)
        #expect(try await Git.text(root, ["show", "HEAD:" + path]) == result)
    }
}

@Test func gitSyncStaleResolutionAndAbort() async throws {
    try await repository { root in
        let before = try await makeIncoming(root)
        let review = try await Git.prepareMerge(before, ref: "refs/heads/feature/archive")
        let merging = try await Git.startMerge(review, allowDivergence: true)
        let session = try await Git.mergeSession(merging)
        let conflict = try await Git.conflict(session, file: try #require(session.conflicts.first))
        let file = root.appendingPathComponent(conflict.file.path)
        try "external edit".write(to: file, atomically: true, encoding: .utf8)
        await #expect(throws: UserError.self) { try await Git.resolve(conflict, result: conflict.local) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "external edit")
        let fresh = try await Git.conflict(session, file: conflict.file)
        try await Git.resolve(fresh, result: fresh.initial)
        await #expect(throws: UserError.self) { try await Git.abortMerge(session) }
        let resolved = try await Git.mergeSession(merging)
        try await Git.abortMerge(resolved)
        #expect(await Git.status(root) == before)
        #expect(try String(contentsOf: file, encoding: .utf8) == conflict.local)
        await #expect(throws: UserError.self) { try await Git.continueMerge(resolved, message: "stale") }
    }
}

@Test func gitSyncProtectsIgnoredFileDuringRealMerge() async throws {
    try await repository { root in
        _ = try await Git.run(root, ["commit", "--allow-empty", "-m", "initial"])
        _ = try await Git.run(root, ["switch", "-c", "incoming"])
        let file = root.appendingPathComponent(".env")
        try "tracked".write(to: file, atomically: true, encoding: .utf8)
        _ = try await Git.run(root, ["add", "-f", ".env"])
        _ = try await Git.run(root, ["commit", "-m", "new file"])
        _ = try await Git.run(root, ["switch", "main"])
        try ".env\n".write(to: root.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        _ = try await Git.run(root, ["add", ".gitignore"])
        _ = try await Git.run(root, ["commit", "-m", "ignore"])
        try "private".write(to: file, atomically: true, encoding: .utf8)
        let before = await Git.status(root)
        let review = try await Git.prepareMerge(before, ref: "refs/heads/incoming")
        #expect(review.diverged)
        await #expect(throws: UserError.self) { try await Git.startMerge(review, allowDivergence: true) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "private")
        #expect(await Git.status(root) == before)
    }
}

@Test func gitSyncCleanMergeWaitsForExplicitCommitAndChecksIndex() async throws {
    try await repository { root in
        _ = try await makeIncoming(root, diverge: false)
        let local = root.appendingPathComponent("local")
        try "mine".write(to: local, atomically: true, encoding: .utf8)
        _ = try await Git.run(root, ["add", "local"])
        _ = try await Git.run(root, ["commit", "-m", "local file"])
        let repo = await Git.status(root)
        let review = try await fetchAndReview(repo)
        let merging = try await Git.startMerge(review, allowDivergence: true)
        #expect(merging.head == repo.head && merging.merging)
        let session = try await Git.mergeSession(merging)
        #expect(session.canContinue && session.repo.stagedChanges.map(\.path) == ["Export.swift"])
        try "external".write(to: local, atomically: true, encoding: .utf8)
        _ = try await Git.run(root, ["add", "local"])
        await #expect(throws: UserError.self) { try await Git.continueMerge(session, message: "stale") }
        let updated = try await Git.mergeSession(merging)
        let lock = root.appendingPathComponent(".git/index.lock")
        try "busy".write(to: lock, atomically: true, encoding: .utf8)
        await #expect(throws: UserError.self) { try await Git.abortMerge(updated) }
        #expect(try String(contentsOf: lock, encoding: .utf8) == "busy")
        try FileManager.default.removeItem(at: lock)
        try hook("exit 1", at: root)
        await #expect(throws: UserError.self) { try await Git.continueMerge(updated, message: "hook") }
        #expect(await Git.status(root) == updated.repo)
        try hook("exit 0", at: root)
        let id = try await Git.continueMerge(updated, message: "merge")
        #expect(await Git.status(root).head == id)
        #expect(try await Git.text(root, ["show", "HEAD:local"]) == "external")
    }
}

@Test func gitSyncRejectsDirtyAndRetargetedMerges() async throws {
    try await repository { root in
        let repo = try await makeIncoming(root)
        let ref = "refs/heads/feature/archive"
        let review = try await Git.prepareMerge(repo, ref: ref)
        let file = root.appendingPathComponent("Export.swift")
        let content = try String(contentsOf: file, encoding: .utf8)
        try "more".write(to: file, atomically: true, encoding: .utf8)
        await #expect(throws: UserError.self) { try await Git.startMerge(review, allowDivergence: true) }
        let dirty = try await Git.prepareMerge(repo, ref: ref)
        #expect(dirty.needsCleanTree)
        await #expect(throws: UserError.self) { try await Git.startMerge(dirty, allowDivergence: true) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "more")
        #expect(try await Git.stashes(repo).isEmpty)
        try content.write(to: file, atomically: true, encoding: .utf8)
        _ = try await Git.run(root, ["update-ref", ref, repo.head])
        await #expect(throws: UserError.self) { try await Git.startMerge(review, allowDivergence: true) }
        #expect(await Git.status(root) == repo)
    }
}

@Test func gitSyncRejectsMovedEndpointsAndDoesNotWriteLocalRefs() async throws {
    try await repository { root in
        let repo = try await makeIncoming(root, diverge: false)
        let source = try await Git.pullSource(repo)
        _ = try await Git.run(root, ["remote", "set-url", "origin", source.endpoint.url + ".new"])
        await #expect(throws: UserError.self) { try await Git.fetch(repo, from: source.endpoint) }
        _ = try await Git.run(root, ["remote", "set-url", "origin", source.endpoint.url])
        _ = try await Git.run(root, ["config", "remote.origin.fetch", "+refs/heads/*:refs/heads/unwanted/*"])
        let before = try await Git.text(root, ["for-each-ref", "refs/heads", "refs/tags"])
        try await Git.fetch(repo, from: source.endpoint)
        #expect(try await Git.text(root, ["for-each-ref", "refs/heads", "refs/tags"]) == before)
        #expect(try await Git.text(root, ["rev-parse", "refs/remotes/origin/main"]).trimmed != repo.head)
        await #expect(throws: UserError.self) { try await Git.pullSource(repo) }
    }
}

@Test func gitSyncConflictCustomMarkersAndLineEndings() async throws {
    let text = "前文\r\n<<<<<<<<< 当前\r\n本地\r\n||||||||| 基准\r\n\r\n=========\r\n远端\r\n>>>>>>>>> 来源"
    let scan = ConflictBlock.scan(text, width: 9)
    let block = try #require(scan.blocks.first)
    #expect(scan.markers && scan.blocks.count == 1)
    #expect(block.local == "本地\r\n" && block.incoming == "远端\r\n" && block.base == "\r\n")
    #expect(text.replacingCharacters(in: block.range, with: block.local) == "前文\r\n本地\r\n")
    #expect(ConflictBlock.scan("<<<<<<< unresolved", width: 7).markers)
    try await repository { root in
        let repo = try await makeIncoming(root)
        let attrs = root.appendingPathComponent(".gitattributes")
        try "*.swift conflict-marker-size=9\n".write(to: attrs, atomically: true, encoding: .utf8)
        _ = try await Git.run(root, ["config", "branch.main.mergeOptions", "-s ours"])
        let review = try await Git.prepareMerge(repo, ref: "refs/heads/feature/archive")
        let merged = try await Git.startMerge(review, allowDivergence: true)
        let session = try await Git.mergeSession(merged)
        let change = try #require(session.conflicts.first)
        let file = try await Git.conflict(session, file: change)
        #expect(file.width == 9 && ConflictBlock.scan(file.initial, width: file.width).blocks.count == 2)
        try "*.swift binary\n".write(to: attrs, atomically: true, encoding: .utf8)
        await #expect(throws: UserError.self) { try await Git.conflict(session, file: change) }
        #expect(!session.canContinue)
    }
}

@Test func gitSyncStagesJustSelectedFileAndKeepsOtherConflicts() async throws {
    try await repository { root in
        let paths = ["工具.sh", "other.txt", "image.bin", "delete.txt"]
        func writeFiles(_ body: String) throws {
            for path in paths {
                let content = (path.hasSuffix(".bin") ? "\0" : "") + body + "\n"
                try Data(content.utf8).write(to: root.appendingPathComponent(path))
            }
        }
        try writeFiles("base")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent(paths[0]).path)
        _ = try await Git.run(root, ["add", "--"] + paths)
        _ = try await Git.run(root, ["commit", "-m", "base"])
        _ = try await Git.run(root, ["switch", "-c", "incoming"])
        try writeFiles("theirs")
        _ = try await Git.run(root, ["rm", "-f", "--", paths[3]])
        _ = try await Git.run(root, ["commit", "-am", "incoming"])
        _ = try await Git.run(root, ["switch", "main"])
        try writeFiles("ours")
        _ = try await Git.run(root, ["commit", "-am", "local"])
        let review = try await Git.prepareMerge(await Git.status(root), ref: "refs/heads/incoming")
        let merging = try await Git.startMerge(review, allowDivergence: true)
        let msg = "合并分支\n\n保留正文\n# 不要提交的注释\n"
        try msg.write(to: root.appendingPathComponent(".git/MERGE_MSG"), atomically: true, encoding: .utf8)
        let session = try await Git.mergeSession(merging)
        #expect(session.message == "合并分支\n\n保留正文")
        #expect(Set(session.conflicts.map(\.path)) == Set(paths))
        for path in paths.suffix(2) {
            let change = try #require(session.conflicts.first { $0.path == path })
            await #expect(throws: UserError.self) { try await Git.conflict(session, file: change) }
        }
        let file = try #require(session.conflicts.first { $0.path == paths[0] })
        let conflict = try await Git.conflict(session, file: file)
        #expect(FileManager.default.isExecutableFile(atPath: root.appendingPathComponent(paths[0]).path))
        let other = try await Git.run(root, ["ls-files", "-u", "-z", "--"] + paths.dropFirst())
        try await Git.resolve(conflict, result: conflict.incoming)
        let remaining = try await Git.mergeSession(merging)
        #expect(remaining.conflicts.count == 3 && !remaining.canContinue)
        #expect(try await Git.run(root, ["ls-files", "-u", "-z", "--"] + paths.dropFirst()) == other)
        #expect(try await Git.text(root, ["show", ":" + paths[0]]) == "theirs\n")
        #expect(try await Git.text(root, ["ls-files", "--stage", "--", paths[0]]).hasPrefix("100755 "))
        await #expect(throws: UserError.self) { try await Git.continueMerge(remaining, message: "still conflicts") }
        let marker = root.appendingPathComponent(".git/CHERRY_PICK_HEAD")
        try merging.head.write(to: marker, atomically: true, encoding: .utf8)
        await #expect(throws: UserError.self) { try await Git.abortMerge(remaining) }
        await #expect(throws: UserError.self) { try await Git.mergeSession(merging) }
        try FileManager.default.removeItem(at: marker)
        try await Git.abortMerge(remaining)
        #expect(try await Git.text(root, ["show", "HEAD:" + paths[0]]) == "ours\n")
    }
}
