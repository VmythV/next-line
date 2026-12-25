import AppKit
import CoreServices
import Observation

@MainActor
@Observable final class GitPanelModel {
    var repositories: [Repository] = []
    var scanning = false
    var view = GitViewState()
    var selectedID: String? {
        get { view.selectedID }
        set { view.selectedID = newValue }
    }
    var currentPath: String? {
        get { view.path }
        set { view.path = newValue }
    }
    var staged: Bool {
        get { view.staged }
        set { view.staged = newValue }
    }
    private(set) var displayedDiff: GitDiff?
    private var previewError = ""
    var preview: String { displayedDiff.map { String(decoding: $0.data, as: UTF8.self) } ?? previewError }
    var marked = Set<String>()
    var selectedRepos = Set<String>()
    var targets: [Repository] {
        if selectedRepos.isEmpty { return activeRepo.map { [$0] } ?? [] }
        return repositories.filter { selectedRepos.contains($0.id) }
    }
    var batch: GitBatch? {
        didSet { if oldValue !== batch { oldValue?.cancelPreview() } }
    }
    var lastBatch: GitBatch?
    var browser: GitBrowser?
    var managing = false
    var problem: String?
    private(set) var writing = false
    var busy: Bool { writing || batch?.phase == .loading }
    private static var writingDirectories = Set<URL>()
    var focused = false
    var focusRequest = 0
    var enlarged = false
    var sideBySide = false
    var ignoreWhitespace = false {
        didSet {
            guard oldValue != ignoreWhitespace, let repo = activeRepo, let change = selectedChange else { return }
            clearDiff()
            show(repo, change, staged: staged)
        }
    }
    @ObservationIgnored var focusOnOpen = false
    @ObservationIgnored weak var previousFocus: NSView?
    var activeRepo: Repository? { repositories.first { $0.id == selectedID } ?? repositories.first }
    var selectedChange: Change? {
        guard let path = currentPath, let repo = activeRepo else { return nil }
        return repo.changes.first { $0.path == path && (staged ? $0.staged : $0.unstaged || $0.untracked || $0.conflict) }
            ?? repo.changes.first { $0.path == path }
    }
    var changedCount: Int { repositories.filter(\.dirty).count }
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var scan: Task<Void, Never>?
    @ObservationIgnored private var refresh: Task<Void, Never>?
    @ObservationIgnored private var readers = [String: Task<Void, Never>]()
    @ObservationIgnored private var diff: Task<Void, Never>?
    @ObservationIgnored private var watcher: RepoWatcher?
    @ObservationIgnored private var dirty: Set<String> = []

    func start(_ project: Project) {
        let showingManager = managing
        pause()
        managing = showingManager
        guard !project.isHome else { return }
        scanning = true
        let (stream, results) = AsyncStream<URL>.makeStream()
        let discovery = Task.detached(priority: .utility) {
            defer { results.finish() }
            return Git.discover(project) { results.yield($0) }
        }
        scan = Task {
            defer { discovery.cancel() }
            var known = Set(self.repositories.map(\.id))
            for await url in stream {
                guard !Task.isCancelled else { return }
                if known.insert(url.path).inserted { self.repositories.append(Repository(root: url)) }
                self.enqueue([url.path])
            }
            guard !Task.isCancelled else { return }
            let roots = await discovery.value
            guard !Task.isCancelled else { return }
            let existing = self.repositories
            self.repositories = roots.map { url in existing.first { $0.root == url } ?? Repository(root: url) }
            if let scope = self.view.scope, !roots.contains(where: { $0.path == scope }) { self.view.scope = nil }
            if !roots.contains(where: { $0.path == self.selectedID }) {
                self.selectedID = roots.first?.path
                self.currentPath = nil
                self.clearDiff()
            }
            self.watchRepositories()
            // Recheck early results that could have changed before the watcher started.
            self.enqueue(roots.map(\.path))
            self.scanning = false
        }
    }

    private func watchRepositories() {
        watcher?.stop()
        let paths = Set(repositories.flatMap { [$0.id] + $0.externalGitDirectories })
        watcher = RepoWatcher(Array(paths)) { [weak self] paths in self?.changed(paths) }
    }

    func forgetWorktree(_ path: String) {
        readers.removeValue(forKey: path)?.cancel()
        dirty.remove(path)
        selectedRepos.remove(path)
        repositories.removeAll { $0.id == path }
        if view.scope == path { view.scope = nil }
        if watcher != nil { watchRepositories() }
    }

    func pause() {
        scan?.cancel()
        refresh?.cancel()
        readers.values.forEach { $0.cancel() }
        readers.removeAll()
        clearDiff()
        batch = nil
        browser = nil
        managing = false
        selectedRepos.removeAll()
        marked.removeAll()
        watcher?.stop()
        watcher = nil
        refresh = nil
        dirty = []
        scanning = false
        focused = false
    }

    func setVisible(_ show: Bool) {
        visible = show
        if show {
            // The watcher keeps status current while collapsed. Only the selected diff was released.
            if watcher == nil { enqueue(repositories.map(\.id)) }
            else if currentPath != nil, let repo = activeRepo { enqueue([repo.id]) }
        } else {
            clearDiff()
            batch = nil
            browser = nil
            managing = false
            focused = false
            enlarged = false
        }
    }

    func locate(_ directory: URL?) -> Repository? {
        guard let directory else { return nil }
        return repositories.filter { directory.inside($0.root) }.max { $0.id.count < $1.id.count }
    }

    @discardableResult
    func focusRepository(at directory: URL?) -> Bool {
        guard batch == nil, browser == nil, let repo = locate(directory), repo.worktree != nil else { return false }
        clearFilters()
        enlarged = false
        view.scope = repo.id
        choose(repo)
        return true
    }

    private func changed(_ paths: [String]) {
        let affected = repositories.filter { repo in
            ([repo.id] + repo.externalGitDirectories).contains { root in
                paths.contains { $0 == root || $0.hasPrefix(root + "/") }
            }
        }
        enqueue(affected.map(\.id))
    }

    func enqueue(_ paths: [String]) {
        dirty.formUnion(paths)
        guard refresh == nil, !dirty.isEmpty else { return }
        refresh = Task {
            let conserve = !visible && ProcessInfo.processInfo.shouldConservePower
            do { try await Task.sleep(for: .milliseconds(conserve ? 450 : 150)) } catch { return }
            self.refresh = nil
            self.readPending()
        }
    }

    // Start another repository as soon as a slot is free, even when one status is slow.
    private func readPending() {
        var pending = repositories.filter { dirty.contains($0.id) && readers[$0.id] == nil }
        if let i = pending.firstIndex(where: { $0.id == selectedID }) { pending.swapAt(0, i) }
        for repo in pending.prefix(3 - readers.count) {
            dirty.remove(repo.id)
            readers[repo.id] = Task {
                let result = await Git.status(repo.root)
                guard !Task.isCancelled else { return }
                self.readers[repo.id] = nil
                self.update(result)
            }
        }
    }

    func update(_ repo: Repository) {
        defer { if refresh == nil && !dirty.isEmpty { readPending() } }
        guard let index = repositories.firstIndex(where: { $0.id == repo.id }) else { return }
        readers.removeValue(forKey: repo.id)?.cancel()
        let old = repositories[index]
        // The file contents can change without changing a single status code.
        if old != repo { repositories[index] = repo }
        if watcher != nil, old.externalGitDirectories != repo.externalGitDirectories { watchRepositories() }
        guard activeRepo?.id == repo.id else { return }
        if old.draftKey != repo.draftKey || old.head != repo.head {
            marked.removeAll()
            clearDiff()
        }
        marked.formIntersection(repo.changes.filter(\.canStage).map(\.path))
        if let change = selectedChange {
            let useIndex = change.staged && (staged || !change.unstaged)
            if visible { show(repo, change, staged: useIndex) }
        } else if currentPath != nil {
            currentPath = nil
            clearDiff()
        }
    }

    private func clearDiff() {
        diff?.cancel()
        displayedDiff = nil
        previewError = ""
    }

    func choose(_ repo: Repository) {
        if selectedID != repo.id { marked.removeAll() }
        if view.scope != nil { view.scope = repo.id }
        clearDiff()
        selectedID = repo.id
        currentPath = nil
    }

    func show(_ repo: Repository, _ change: Change, staged: Bool) {
        diff?.cancel()
        if selectedID != repo.id { marked.removeAll() }
        if view.scope != nil { view.scope = repo.id }
        if selectedID != repo.id || currentPath != change.path || self.staged != staged { clearDiff() }
        selectedID = repo.id
        currentPath = change.path
        self.staged = staged
        let ignore = ignoreWhitespace && !change.untracked
        diff = Task {
            do {
                let data = try await Git.diff(repo, change: change, staged: staged, ignoreWhitespace: ignore)
                guard !Task.isCancelled else { return }
                self.displayedDiff = GitDiff(data, change: change, staged: staged, ignoringWhitespace: ignore)
                self.previewError = ""
            } catch {
                guard !Task.isCancelled else { return }
                self.displayedDiff = nil
                self.previewError = error.localizedDescription
            }
        }
    }

    func openBrowser(_ tab: GitBrowser.Tab, repo: Repository? = nil) {
        guard !busy, batch == nil, let target = repo ?? activeRepo, tab == .history || target.worktree != nil else { return }
        if tab != .history && target.id != activeRepo?.id { choose(target) }
        problem = nil
        let single = repositories.count == 1 || (tab == .history && repo != nil)
        browser = GitBrowser(tab, historyID: single ? target.id : "")
    }

    func openHistory(_ result: CommitResult) {
        guard !busy else { return }
        guard let repo = repositories.first(where: { $0.id == result.repo.id && $0.worktree == result.repo.worktree }) else {
            problem = "原工作树已变化，无法定位这条提交。"
            return
        }
        batch = nil
        openBrowser(.history, repo: repo)
        browser?.selectedID = repo.id + "\0" + result.id
        if repo.head != result.id { browser?.filter.hash = result.id }
    }

    func openBatch(_ kind: GitBatch.Kind, rows: [GitBatch.Row]? = nil) {
        guard !busy, browser == nil else { return }
        let items = rows ?? targets.map { GitBatch.Row($0) }
        guard !items.isEmpty else { return }
        guard (rows != nil || selectedRepos.isEmpty || items.count == selectedRepos.count),
              items.allSatisfy({ item in
                  repositories.contains { $0.id == item.id && $0.worktree == item.repo.worktree }
              }) else {
            problem = "仓库已解除关联或工作树已变化，请关闭预览并重新选择。"
            return
        }
        let next = GitBatch(kind, rows: items)
        batch = next
        problem = nil
        next.prepare()
    }

    func write(_ repo: Repository, operation: @escaping @MainActor () async throws -> Void) {
        guard activeRepo?.id == repo.id else { return }
        write([repo]) {
            do { try await operation() }
            catch { self.problem = "\(repo.root.lastPathComponent) · \(error.localizedDescription)" }
            self.update(await Git.status(repo.root))
        }
    }

    func write(_ repos: [Repository], operation: @escaping @MainActor () async -> Void) {
        guard !busy, !repos.isEmpty else { return }
        let directories = Set(repos.compactMap { $0.worktree?.commonDirectory })
        guard repos.allSatisfy({ repo in
            repo.worktree != nil && repositories.contains { $0.id == repo.id && $0.worktree == repo.worktree }
        }) else {
            problem = "请重新核对仓库范围和关联工作树。"
            return
        }
        guard Self.writingDirectories.isDisjoint(with: directories) else {
            problem = "关联工作树正在写入，请稍后重试。"
            return
        }
        Self.writingDirectories.formUnion(directories)
        writing = true
        problem = nil
        // A confirmed write belongs to this project, even if its panel disappears.
        Task {
            await operation()
            Self.writingDirectories.subtract(directories)
            self.writing = false
        }
    }

    func changeFiles(_ repo: Repository, _ changes: [Change], unstage: Bool) {
        let modules = changes.filter { $0.submodule.hasPrefix("S") }
        if !unstage, !modules.isEmpty {
            let names = modules.map(\.path).joined(separator: "\n")
            guard confirm("更新父仓库中的子模块引用？", "\(repo.id)\n\(names)\n只暂存父仓库中的引用变化，不提交子模块内的文件。",
                          action: "暂存引用") else { return }
        }
        write(repo) {
            try await Git.changeFiles(repo, changes: changes, unstage: unstage)
            if self.activeRepo?.id == repo.id { self.marked.subtract(changes.map(\.path)) }
        }
    }
}



@MainActor
private final class RepoWatcher {
    private var stream: FSEventStreamRef?
    let change: ([String]) -> Void

    init?(_ roots: [String], change: @escaping ([String]) -> Void) {
        guard !roots.isEmpty else { return nil }
        self.change = change
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, data, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<RepoWatcher>.fromOpaque(info).takeUnretainedValue()
            let raw = data.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            let paths = (0..<count).map { (String(cString: raw[$0]) as NSString).standardizingPath }
            MainActor.assumeIsolated { watcher.change(paths) }
        }
        guard let handle = FSEventStreamCreate(nil, callback, &context, roots as CFArray,
                                              FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.2,
                                              FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot)) else { return nil }
        stream = handle
        FSEventStreamSetDispatchQueue(handle, .main)
        if !FSEventStreamStart(handle) { stop(); return nil }
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }
}
