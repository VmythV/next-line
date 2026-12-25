import Foundation
import Observation

@MainActor @Observable final class GitSync {
    var ref = ""
    var upstream: PullSource?
    var review: MergeReview?
    var session: MergeSession?
    var message = ""
    var editing: GitConflict?
    var loading = false
    var problem: String?

    func load(_ repo: Repository) async {
        guard !Task.isCancelled else { return }
        loading = true
        problem = nil
        upstream = nil
        review = nil
        let pending = repo.merging || repo.rebasing || repo.changes.contains(where: \.conflict)
        if !pending { session = nil }
        do {
            if pending {
                let current = try await Git.mergeSession(repo)
                guard !Task.isCancelled else { return }
                if session?.repo.draftKey != current.repo.draftKey || session?.repo.head != current.repo.head ||
                    session?.source != current.source || message == session?.message {
                    message = current.message
                }
                session = current
            } else if ref.isEmpty {
                let source = try await Git.pullSource(repo)
                guard !Task.isCancelled else { return }
                upstream = source
            } else {
                let comparison = try await Git.prepareMerge(repo, ref: ref)
                guard !Task.isCancelled else { return }
                review = comparison
            }
        } catch {
            guard !Task.isCancelled else { return }
            session = nil
            problem = error.localizedDescription
        }
        loading = false
    }

    func fetchForPull(_ repo: Repository, browser: GitBrowser, space: Space) {
        guard let source = upstream, ref.isEmpty else { return }
        review = nil
        browser.perform(space.git, repo: repo, note: "抓取完成，当前分支尚未更改") {
            guard try await Git.pullSource(repo) == source else { throw UserError("上游已变化，请刷新后再抓取。") }
            try await space.fetch(repo, from: source.endpoint, requiring: source.branch)
            self.review = try await Git.prepareMerge(repo, ref: source.ref, upstream: source)
        }
    }

    func integrate(_ comparison: MergeReview, allowDivergence: Bool, browser: GitBrowser, git: GitPanelModel) {
        let note = comparison.diverged ? "已开始合并，请核对结果后继续" : "已快进至 \(comparison.source.tip.shortID)"
        browser.perform(git, repo: comparison.repo, note: note) {
            _ = try await Git.startMerge(comparison, allowDivergence: allowDivergence)
            self.review = nil
        }
    }

    func openConflict(_ file: Change, in session: MergeSession, browser: GitBrowser, git: GitPanelModel) async {
        guard !loading, !git.busy, editing == nil else { return }
        problem = nil
        do {
            let draft = try await Git.conflict(session, file: file)
            guard editing == nil, git.browser === browser, [.sync, .rebase].contains(browser.tab), git.activeRepo?.id == session.repo.id,
                  self.session?.index == session.index, !git.busy else { return }
            git.problem = nil
            editing = draft
        } catch { problem = error.localizedDescription }
    }

    func resolve(_ conflict: GitConflict, result: String, browser: GitBrowser, git: GitPanelModel) {
        guard editing?.id == conflict.id else { return }
        browser.perform(git, repo: conflict.session.repo, note: "已标记解决 · \(conflict.file.path)") {
            try await Git.resolve(conflict, result: result)
            self.editing = nil
        }
    }

    func finish(_ session: MergeSession, browser: GitBrowser, git: GitPanelModel) {
        let draft = message
        browser.perform(git, repo: session.repo, note: "合并已提交") {
            _ = try await Git.continueMerge(session, message: draft)
        }
    }

    func abort(_ session: MergeSession, browser: GitBrowser, git: GitPanelModel) {
        browser.perform(git, repo: session.repo, note: "已中止合并") { try await Git.abortMerge(session) }
    }
}
