import AppKit
import CoreServices
import Observation

@MainActor
@Observable final class GitPanelModel {
    var repositories: [Repository] = []
    var scanning = false
    var selectedID: String?
    var currentPath: String?
    var staged = false
    var preview = ""
    var focused = false
    var enlarged = false
    @ObservationIgnored var focusOnOpen = false
    @ObservationIgnored weak var previousFocus: NSView?
    var activeRepo: Repository? { repositories.first { $0.id == selectedID } ?? repositories.first }
    var selectedChange: Change? { activeRepo?.changes.first { $0.path == currentPath } }
    var changedCount: Int { repositories.filter(\.dirty).count }
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var scan: Task<Void, Never>?
    @ObservationIgnored private var refresh: Task<Void, Never>?
    @ObservationIgnored private var diff: Task<Void, Never>?
    @ObservationIgnored private var watcher: RepoWatcher?
    @ObservationIgnored private var dirty: Set<String> = []

    func start(_ project: Project) {
        pause()
        guard !project.isHome else { return }
        scanning = true
        let discovery = Task.detached(priority: .utility) { Git.discover(project) }
        scan = Task {
            let roots = await withTaskCancellationHandler { await discovery.value } onCancel: { discovery.cancel() }
            guard !Task.isCancelled else { return }
            let existing = self.repositories
            self.repositories = roots.map { url in existing.first { $0.root == url } ?? Repository(root: url) }
            if !roots.contains(where: { $0.path == self.selectedID }) {
                self.selectedID = roots.first?.path
                self.currentPath = nil
                self.preview = ""
            }
            self.watchRepositories()
            self.enqueue(roots.map(\.path))
            self.scanning = false
        }
    }

    private func watchRepositories() {
        watcher?.stop()
        let paths = Set(repositories.flatMap { [$0.id] + $0.externalGitDirectories })
        watcher = RepoWatcher(Array(paths)) { [weak self] paths in self?.changed(paths) }
    }

    func pause() {
        scan?.cancel()
        refresh?.cancel()
        diff?.cancel()
        watcher?.stop()
        watcher = nil
        refresh = nil
        dirty = []
        scanning = false
    }

    func setVisible(_ show: Bool) {
        visible = show
        if show { enqueue(repositories.map(\.id)) }
        else {
            diff?.cancel()
            preview = ""
            focused = false
            enlarged = false
        }
    }

    func locate(_ directory: URL?) -> Repository? {
        guard let directory else { return nil }
        return repositories.filter { directory.inside($0.root) }.max { $0.id.count < $1.id.count }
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
            while !self.dirty.isEmpty {
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                var pending = self.repositories.filter { self.dirty.contains($0.id) }
                if let i = pending.firstIndex(where: { $0.id == self.selectedID }) { pending.swapAt(0, i) }
                self.dirty.removeAll()
                await withTaskGroup(of: Repository.self) { group in
                    var iterator = pending.makeIterator()
                    for _ in 0..<3 {
                        if let repo = iterator.next() { group.addTask { await Git.status(repo.root) } }
                    }
                    for await result in group {
                        guard !Task.isCancelled else { break }
                        if let index = self.repositories.firstIndex(where: { $0.id == result.id }) {
                            let rebind = self.repositories[index].externalGitDirectories != result.externalGitDirectories
                            self.repositories[index] = result
                            if rebind { self.watchRepositories() }
                            if self.activeRepo?.id == result.id {
                                if let change = self.selectedChange {
                                    let useIndex = change.staged && (self.staged || !change.unstaged)
                                    if self.visible { self.show(result, change, staged: useIndex) }
                                } else { self.choose(result) }
                            }
                        }
                        if let repo = iterator.next() { group.addTask { await Git.status(repo.root) } }
                    }
                }
                guard !Task.isCancelled else { return }
            }
            self.refresh = nil
        }
    }

    func choose(_ repo: Repository) {
        diff?.cancel()
        selectedID = repo.id
        currentPath = nil
        preview = ""
    }

    func show(_ repo: Repository, _ change: Change, staged: Bool) {
        diff?.cancel()
        if selectedID != repo.id || currentPath != change.path || self.staged != staged { preview = "" }
        selectedID = repo.id
        currentPath = change.path
        self.staged = staged
        diff = Task {
            do {
                let data = try await Git.diff(repo, change: change, staged: staged)
                guard !Task.isCancelled else { return }
                self.preview = String(decoding: data, as: UTF8.self)
            } catch {
                if !Task.isCancelled { self.preview = error.localizedDescription }
            }
        }
    }
}

extension Space {
    func toggleGit() {
        project.gitVisible.toggle()
        if project.gitVisible {
            git.previousFocus = deck.window?.firstResponder as? NSView
            git.focusOnOpen = true
        } else {
            git.enlarged = false
            if let previous = git.previousFocus, let window = deck.window, previous.window === window,
               !previous.isHiddenOrHasHiddenAncestor {
                window.makeFirstResponder(previous)
            } else { focusTerminal() }
            git.previousFocus = nil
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
