import Foundation
import Observation

@MainActor @Observable final class GitBatch: Identifiable {
    enum Kind: String { case commit = "提交", push = "推送", fetch = "抓取" }
    enum Phase { case loading, review, checking, running, finished }
    enum State { case waiting, checking, working, success, failed, unknown, skipped }

    @MainActor @Observable final class Row: Identifiable {
        let id: String
        var repo: Repository
        var commit: CommitReview?
        var remotes = [String]()
        var target: PushTarget {
            didSet {
                if target != oldValue { push = nil; fetch = nil; issue = nil; comparison = nil }
            }
        }
        var push: PushReview?
        var fetch: GitEndpoint?
        var comparison: String?
        var issue: String?
        var state = State.waiting
        var result: CommitResult?
        var note = ""
        var superproject: String?

        init(_ repo: Repository, target: PushTarget = PushTarget()) {
            self.id = repo.id
            self.repo = repo
            self.target = target
        }

        var name: String { repo.root.lastPathComponent }
        var blocker: String? { issue ?? commit?.blocker ?? push?.blocker }
    }

    let id = UUID()
    let kind: Kind
    private(set) var rows: [Row]
    private(set) var phase = Phase.review
    var stop = false
    var offerPush = false
    @ObservationIgnored private var preparation: Task<Void, Never>?

    init(_ kind: Kind, rows: [Row]) {
        self.kind = kind
        self.rows = rows
    }

    var executing: Bool { phase == .checking || phase == .running }
    var completed: [Row] { rows.filter { $0.state == .success } }
    var retryable: [Row] { rows.filter { $0.state == .failed } }
    var uncertain: [Row] { rows.filter { $0.state == .unknown } }
    var summary: String {
        var parts = ["\(rows.count) 个仓库", "\(kind.rawValue)成功 \(completed.count) 个"]
        if !retryable.isEmpty { parts.append("失败 \(retryable.count) 个") }
        if !uncertain.isEmpty { parts.append("待核实 \(uncertain.count) 个") }
        let skipped = rows.filter { $0.state == .skipped }.count
        if skipped > 0 { parts.append("未执行 \(skipped) 个") }
        return parts.joined(separator: "，")
    }

    var scopeProblem: String? {
        if kind == .fetch { return nil }
        var directories = Set<URL>(), destinations = Set<String>()
        for row in rows {
            if let dir = row.repo.worktree?.commonDirectory, !directories.insert(dir).inserted {
                return "勾选了同一仓库的多个工作树，请分别处理。"
            }
            if let parent = row.superproject, rows.contains(where: { $0.id == parent }) {
                return "「\(row.name)」是所选仓库的子模块。请先处理子模块，再核对父仓库引用。"
            }
            if let push = row.push, !destinations.insert(push.endpoint.url + "\0" + push.target.ref).inserted {
                return "两个仓库将写入同一远端分支，请分别处理。"
            }
        }
        return nil
    }

    func canExecute(_ project: Project) -> Bool {
        guard phase == .review, !rows.isEmpty, scopeProblem == nil else { return false }
        if kind == .fetch {
            return rows.contains { $0.fetch != nil } && rows.allSatisfy { $0.fetch != nil || $0.issue != nil }
        }
        return rows.allSatisfy { row in
            guard row.blocker == nil else { return false }
            if kind == .push { return row.push != nil && row.push?.target == row.target }
            let message = project.gitDrafts[row.repo.draftKey] ?? ""
            return row.commit != nil && !message.trimmed.isEmpty && !message.contains("\0")
        }
    }

    func remove(_ row: Row) {
        guard phase == .review, rows.count > 1 else { return }
        rows.removeAll { $0 === row }
    }

    func cancelPreview() {
        preparation?.cancel()
        preparation = nil
    }

    func prepare(refresh: Bool = false) {
        guard phase == .review else { return }
        phase = .loading
        preparation = Task {
            for row in rows {
                guard !Task.isCancelled else { return }
                row.state = .checking
                row.issue = nil
                row.comparison = nil
                row.push = nil
                row.fetch = nil
                row.commit = nil
                do {
                    let repo = refresh ? await Git.status(row.repo.root) : try await Git.checked(row.repo)
                    if let failure = repo.failure { throw UserError(failure) }
                    guard repo.worktree != nil, row.repo.worktree == nil || row.repo.worktree == repo.worktree else {
                        throw UserError("目录对应的仓库已变化，请关闭预览并重新选择。")
                    }
                    if row.repo.draftKey != repo.draftKey { row.target = PushTarget() }
                    row.repo = repo
                    if kind != .fetch, rows.count > 1 {
                        let parent = try await Git.text(repo.root, ["rev-parse", "--show-superproject-working-tree"])
                        row.superproject = parent.isEmpty ? nil : URL(fileURLWithPath: String(parent.dropLast())).resolvingSymlinksInPath().path
                    }
                    switch kind {
                    case .commit:
                        let snapshot = try await Git.prepareCommit(repo)
                        row.repo = snapshot.repo
                        row.commit = snapshot
                    case .fetch:
                        let options = try await Git.remoteOptions(repo)
                        row.remotes = options.remotes
                        if !row.remotes.contains(row.target.remote) {
                            row.target.remote = !options.target.remote.isEmpty ? options.target.remote :
                                row.remotes.contains("origin") ? "origin" : row.remotes.count == 1 ? row.remotes[0] : ""
                        }
                        if !row.target.remote.isEmpty {
                            row.fetch = try await Git.remoteEndpoint(repo, name: row.target.remote)
                        }
                    case .push:
                        let options = try await Git.pushOptions(repo)
                        row.remotes = options.remotes
                        if row.target == PushTarget() || (!row.target.remote.isEmpty && !options.remotes.contains(row.target.remote)) {
                            row.target = options.target
                        }
                        if !row.target.remote.isEmpty, !row.target.branch.isEmpty {
                            row.push = try await Git.preparePush(repo, target: row.target)
                        }
                    }
                } catch { row.issue = error.localizedDescription }
                row.state = .waiting
            }
            guard !Task.isCancelled else { return }
            phase = .review
            preparation = nil
        }
    }

    func unstage(_ change: Change, in row: Row, git: GitPanelModel) {
        guard git.batch === self, phase == .review, let snapshot = row.commit else { return }
        git.write([row.repo]) {
            do {
                let current = try await Git.prepareCommit(snapshot.repo)
                guard current.entries == snapshot.entries else { throw UserError("暂存区已变化，请重新核对。") }
                try await Git.changeFiles(current.repo, changes: [change], unstage: true)
                row.commit = try await Git.prepareCommit(current.repo)
                row.issue = nil
            } catch { row.issue = error.localizedDescription }
            git.update(await Git.status(row.repo.root))
        }
    }

    func compare(_ row: Row, git: GitPanelModel) {
        guard git.batch === self, phase == .review, let review = row.push, review.diverged else { return }
        git.write([row.repo]) {
            do { row.comparison = try await Git.fetchComparison(review); row.issue = nil }
            catch { row.issue = error.localizedDescription }
        }
    }

    func execute(in space: Space, thenPush: Bool = false) {
        let git = space.git
        guard git.batch === self, !git.busy, canExecute(space.project) else { return }
        if kind == .commit && !space.saveProject() {
            git.problem = "无法保存提交草稿，请检查本机存储后重试。"
            return
        }
        let drafts = space.project.gitDrafts
        offerPush = thenPush
        let targets = kind == .fetch ? rows.filter { $0.fetch != nil } : rows
        git.write(targets.map(\.repo)) {
            let previous = git.lastBatch
            git.lastBatch = self
            self.phase = .checking
            for row in self.rows where !self.stop && self.kind != .fetch {
                row.state = .checking
                do {
                    if let commit = row.commit { try await Git.validateCommit(commit, message: drafts[commit.repo.draftKey] ?? "") }
                    if let push = row.push { try await Git.validatePush(push) }
                } catch {
                    row.issue = error.localizedDescription
                    git.update(await Git.status(row.repo.root))
                }
                row.state = .waiting
            }
            if self.kind != .fetch, let blocked = self.rows.first(where: { $0.issue != nil }) {
                git.lastBatch = previous
                if git.batch !== self {
                    git.problem = "预检未通过，未执行\(self.kind.rawValue)。\(blocked.name) · \(blocked.issue ?? "")"
                }
                self.phase = .review
                self.stop = false
                return
            }

            self.phase = .running
            for row in self.rows {
                if self.stop { row.state = .skipped; continue }
                row.state = .working
                do {
                    if self.kind == .fetch {
                        guard let endpoint = row.fetch else { throw UserError(row.issue ?? "请先选择远端。") }
                        try await space.fetch(row.repo, from: endpoint)
                        row.state = .success
                        row.note = "已更新 \(endpoint.name) 的远端跟踪分支"
                    } else if let snapshot = row.commit {
                        let key = snapshot.repo.draftKey
                        let message = drafts[key] ?? ""
                        let result = try await Git.commit(snapshot, message: message)
                        row.result = result
                        row.state = result.verified ? .success : .unknown
                        row.note = result.verified ? "已提交 · \(result.shortID)" : "提交 \(result.shortID) 与预览未能核对，请查看实际内容。"
                        if result.verified, space.project.gitDrafts[key] == message {
                            space.project.gitDrafts[key] = nil
                            space.saveProject()
                        }
                    } else if let push = row.push {
                        switch try await Git.push(push) {
                        case .confirmed(let message): row.state = .success; row.note = message
                        case .unknown(let message): row.state = .unknown; row.note = message
                        }
                    }
                } catch {
                    row.note = error.localizedDescription
                    row.state = .failed
                }
                let current = await Git.status(row.repo.root)
                git.update(current)
                if row.state == .failed, self.kind == .commit,
                   current.failure != nil || current.head != row.repo.head || current.branch != row.repo.branch {
                    row.state = .unknown
                    row.note += " 请先检查本地历史，避免重复提交。"
                }
            }
            for row in self.rows {
                row.commit = nil
                row.fetch = nil
                if row.state != .unknown { row.push = nil }
            }
            self.phase = .finished
            if self.kind != .fetch { git.selectedRepos.removeAll() }
            space.project.gitSummary = self.summary
            space.saveProject()
            if self.rows.count == 1, !self.offerPush, self.completed.count == 1, git.batch === self {
                git.batch = nil
            }
        }
    }

    func verifyUnknown(in space: Space) {
        guard phase == .finished, kind == .push else { return }
        let pending = uncertain
        space.git.write(pending.map(\.repo)) {
            for row in pending {
                guard let review = row.push else { continue }
                do {
                    let delivered = try await Git.checkDelivery(review)
                    row.state = delivered ? .success : .failed
                    row.note = delivered ? "已核实远端包含本次提交" : "远端仍为原状态，可重新预览后重试。"
                    if delivered && row.target.track { row.note += "，请检查上游设置。" }
                    row.push = nil
                } catch { row.note = error.localizedDescription }
            }
            space.project.gitSummary = self.summary
            space.saveProject()
        }
    }

    func retry(_ git: GitPanelModel) {
        guard phase == .finished else { return }
        let items = retryable.map { Row($0.repo, target: $0.target) }
        if !items.isEmpty { git.openBatch(kind, rows: items) }
    }

    func previewPush(_ git: GitPanelModel) {
        guard phase == .finished, kind == .commit else { return }
        let items = completed.compactMap { row -> Row? in
            guard let result = row.result, result.verified else { return nil }
            var source = row.repo
            source.head = result.id
            return Row(source)
        }
        if !items.isEmpty { git.openBatch(.push, rows: items) }
    }
}
