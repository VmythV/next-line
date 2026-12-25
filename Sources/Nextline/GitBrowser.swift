import Foundation
import Observation

@MainActor @Observable final class GitBrowser: Identifiable {
    enum Tab: String, CaseIterable {
        case branches = "分支", history = "历史", stash = "搁置", sync = "拉取与合并"
        case worktrees = "工作树", rebase = "变基"
    }

    var tab: Tab
    var rebasePlan: RebasePlan?
    var reviewingRebase = false
    let sync = GitSync()
    var historyID: String
    var filter = HistoryFilter()
    var selectedID: String?
    var base: GitCommit?
    var notice: String?
    var refresh = 0
    private(set) var commits = [GitCommit]()
    private(set) var loading = false
    private(set) var failures = [String: String]()
    private(set) var more = Set<String>()
    @ObservationIgnored private var offsets = [String: Int]()

    init(_ tab: Tab, historyID: String) {
        self.tab = tab
        self.historyID = historyID
    }

    func showHistory(_ id: String, branch: String = "") {
        historyID = id
        filter.branch = branch
        selectedID = nil
        base = nil
        tab = .history
    }

    func loadHistory(_ repos: [Repository], append: Bool) async {
        guard !Task.isCancelled else { return }
        let previousID = selectedID
        loading = true
        if !append {
            commits = []
            failures = [:]
            more = []
            offsets = [:]
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
        }
        let filter = filter, startingOffsets = offsets
        let pending = repos.filter { !append || more.contains($0.id) }
        await withTaskGroup(of: (String, Result<HistoryPage, Error>)?.self) { group in
            var iterator = pending.makeIterator()
            func enqueue(_ repo: Repository) {
                let offset = startingOffsets[repo.id, default: 0]
                group.addTask {
                    do { return (repo.id, .success(try await Git.history(repo, filter: filter, skip: offset))) }
                    catch { return (repo.id, .failure(error)) }
                }
            }
            for _ in 0..<3 {
                if let repo = iterator.next() { enqueue(repo) }
            }
            var seen = Set(commits.map(\.id))
            var additions = [GitCommit]()
            for await update in group {
                guard !Task.isCancelled else { break }
                // Coalesce fast replies before reordering the table without waiting for slow repositories.
                guard let (id, result) = update else {
                    commits = (commits + additions).sorted {
                        $0.date == $1.date ? $0.repo.id < $1.repo.id : $0.date > $1.date
                    }
                    additions = []
                    continue
                }
                switch result {
                case .success(let page):
                    failures[id] = nil
                    offsets[id, default: 0] += page.commits.count
                    if page.more { more.insert(id) } else { more.remove(id) }
                    let entries = page.commits.filter { seen.insert($0.id).inserted }
                    if repos.count == 1 {
                        commits += entries
                    } else if !entries.isEmpty {
                        if additions.isEmpty {
                            group.addTask {
                                try? await Task.sleep(for: .milliseconds(80))
                                return nil
                            }
                        }
                        additions += entries
                    }
                case .failure(let error):
                    failures[id] = error.localizedDescription
                }
                if let repo = iterator.next() { enqueue(repo) }
            }
        }
        guard !Task.isCancelled else { return }
        if !commits.contains(where: { $0.id == selectedID }) {
            selectedID = commits.first { $0.id == previousID }?.id ?? commits.first?.id
        }
        loading = false
    }

    func perform(_ git: GitPanelModel, repo: Repository, note: String,
                 _ operation: @escaping @MainActor () async throws -> Void) {
        guard git.browser === self, !git.busy else { return }
        notice = nil
        git.write(repo) {
            try await operation()
            self.notice = note
        }
    }

    func switchTo(_ target: BranchTarget, repo: Repository, git: GitPanelModel) {
        guard git.browser === self, !git.busy else { return }
        if git.activeRepo?.id != repo.id { git.choose(repo) }
        tab = .branches
        perform(git, repo: repo, note: "已切换分支") { try await Git.switchBranch(repo, to: target) }
    }
}
