import Foundation

enum RepositoryFilter: String, CaseIterable, Codable {
    case all = "全部状态", changed = "有变更", outgoing = "待推送", conflict = "有冲突"

    func matches(_ repo: Repository) -> Bool {
        switch self {
        case .all: true
        case .changed: repo.dirty
        case .outgoing: repo.trackingKnown && repo.ahead > 0
        case .conflict: repo.changes.contains(where: \.conflict)
        }
    }
}

struct GitViewState: Codable, Equatable, Sendable {
    var selectedID: String?
    var path: String?
    var staged = false
    var scope: String?
    var filter = RepositoryFilter.all
    var query = ""
}

extension Project {
    func repoName(_ repo: Repository) -> String {
        gitAliases?[repo.id] ?? repo.root.lastPathComponent
    }

    func repoPath(_ repo: Repository) -> String {
        if repo.id == path { return repo.root.lastPathComponent }
        return repo.id.hasPrefix(path + "/") ? String(repo.id.dropFirst(path.count + 1)) : repo.root.shortPath
    }
}

struct GitFileRow: Identifiable {
    let repo: Repository
    let file: Change
    let staged: Bool
    var id: String { repo.id + "\0" + file.path + (staged ? "\0i" : "\0w") }
    var group: String { file.conflict ? "冲突" : staged ? "已暂存" : file.untracked ? "未跟踪" : "未暂存" }
}

struct GitListing: Identifiable {
    let repo: Repository
    let files: [Change]
    var id: String { repo.id }

    var rows: [GitFileRow] {
        let staged = files.filter(\.staged).map { GitFileRow(repo: repo, file: $0, staged: true) }
        func working(_ match: KeyPath<Change, Bool>) -> [GitFileRow] {
            files.filter { $0[keyPath: match] }.map { GitFileRow(repo: repo, file: $0, staged: false) }
        }
        return working(\.conflict) + staged + working(\.unstaged) + working(\.untracked)
    }

    var priority: Int {
        if repo.changes.contains(where: \.conflict) { return 0 }
        if repo.dirty { return 1 }
        return 2
    }
}

extension Space {
    func includeRepository(_ url: URL, replacing old: Repository? = nil) {
        guard !git.busy else { return }
        let root = url.standardizedFileURL.resolvingSymlinksInPath()
        if let old, old.id != root.path {
            if !project.ignoredRepos.contains(old.id) { project.ignoredRepos.append(old.id) }
            project.includedRepos.removeAll { $0 == old.id }
        }
        project.ignoredRepos.removeAll { $0 == root.path }
        if !project.includedRepos.contains(root.path) { project.includedRepos.append(root.path) }
        git.clearFilters()
        git.selectedID = root.path
        git.currentPath = nil
        git.start(project)
    }

    func ignoreRepository(_ repo: Repository) {
        guard !git.busy else { return }
        if !project.ignoredRepos.contains(repo.id) { project.ignoredRepos.append(repo.id) }
        project.includedRepos.removeAll { $0 == repo.id }
        git.start(project)
    }
}

extension GitPanelModel {
    func listing(in project: Project) -> [GitListing] {
        let query = view.query.trimmed
        return repositories.compactMap { repo -> GitListing? in
            guard (view.scope == nil || view.scope == repo.id), view.filter.matches(repo) else { return nil }
            if query.isEmpty || project.repoName(repo).localizedStandardContains(query)
                || project.repoPath(repo).localizedStandardContains(query) || repo.title.localizedStandardContains(query) {
                return GitListing(repo: repo, files: repo.changes)
            }
            let files = repo.changes.filter { $0.path.localizedStandardContains(query) || $0.original?.localizedStandardContains(query) == true }
            return files.isEmpty ? nil : GitListing(repo: repo, files: files)
        }.sorted { $0.priority < $1.priority }
    }

    var selectedRowID: String? {
        guard let repo = activeRepo, let change = selectedChange else { return nil }
        return GitFileRow(repo: repo, file: change, staged: staged).id
    }

    func clearFilters() {
        view.scope = nil
        view.filter = .all
        view.query = ""
    }

    @discardableResult
    func step(_ direction: Int, in project: Project) -> Bool {
        let rows = listing(in: project).flatMap(\.rows)
        guard !rows.isEmpty else { return false }
        let selected = selectedRowID
        let index = rows.firstIndex { $0.id == selected }
        let next = index.map { $0 + direction } ?? (direction > 0 ? 0 : rows.count - 1)
        guard rows.indices.contains(next) else { return false }
        let row = rows[next]
        show(row.repo, row.file, staged: row.staged)
        return true
    }
}
