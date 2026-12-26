import AppKit
import Observation

@MainActor
struct SavedFocus {
    private weak var view: NSView?
    private let selection: NSRange?

    init?(_ window: NSWindow?) {
        guard let responder = window?.firstResponder as? NSView else { return nil }
        // AppKit reuses one field editor across the window. Remember its owning control.
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSTextField {
            view = field
            selection = editor.selectedRange()
        } else {
            view = responder
            selection = nil
        }
    }

    func restore(in window: NSWindow?) -> Bool {
        guard let window, let view else { return false }
        if selection != nil { window.contentView?.layoutSubtreeIfNeeded() }
        guard view.window === window, !view.isHiddenOrHasHiddenAncestor, window.makeFirstResponder(view) else { return false }
        if let selection, let editor = (view as? NSTextField)?.currentEditor() as? NSTextView,
           NSMaxRange(selection) <= (editor.string as NSString).length {
            editor.setSelectedRange(selection)
        }
        return true
    }
}

extension ProcessInfo {
    var shouldConservePower: Bool {
        let state = thermalState
        return isLowPowerModeEnabled || state == .serious || state == .critical
    }
}

@MainActor
func confirm(_ title: String, _ detail: String, action: String) -> Bool {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = detail
    alert.addButton(withTitle: action)
    alert.addButton(withTitle: "取消")
    alert.buttons[0].keyEquivalent = ""
    alert.buttons[1].keyEquivalent = "\r"
    return alert.runModal() == .alertFirstButtonReturn
}

@MainActor
func askName(_ title: String, initial: String) -> String? {
    let alert = NSAlert()
    alert.messageText = title
    let field = NSTextField(string: initial)
    field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
    alert.accessoryView = field
    alert.addButton(withTitle: "确定")
    alert.addButton(withTitle: "取消")
    alert.window.initialFirstResponder = field
    guard alert.runModal() == .alertFirstButtonReturn, !field.stringValue.trimmed.isEmpty else { return nil }
    return field.stringValue.trimmed
}

enum AppTheme: String {
    case system, light, dark

    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

@MainActor
@Observable final class Workspace {
    let store: Storage
    var spaces: [Space]
    var selected: Space {
        didSet { selected.workspace = self }
    }
    var showArchive = false
    var overview: OverviewQuery?
    var backingUp = false
    @ObservationIgnored var lastBackup: Date?
    var sidebarHidden = false
    var inspectorHidden = false
    var focusMode = false
    var conservingPower = ProcessInfo.processInfo.shouldConservePower
    var theme = AppTheme(rawValue: UserDefaults.standard.string(forKey: "appearance") ?? "") ?? .system {
        didSet {
            UserDefaults.standard.set(theme.rawValue, forKey: "appearance")
            NSApp.appearance = theme.appearance
        }
    }
    var projectFilter = ""
    var focusSearch = 0
    weak var window: WorkspaceWindow?
    var gitFloating = UserDefaults.standard.bool(forKey: "gitFloating")
    @ObservationIgnored var gitWindow: GitWindow?
    @ObservationIgnored private var scrollbackBudget = 80_000

    init(store: Storage, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        self.store = store
        var projects = try store.projects()
        if projects.isEmpty {
            let first = Project(directory: home, home: true)
            try store.save(first)
            projects = [first]
        }
        let all = try projects.map { try Space(project: $0, store: store) }
        let last = UserDefaults.standard.string(forKey: "lastProject")
        spaces = all
        selected = all.first { !$0.project.archived && $0.id.uuidString == last }
            ?? all.first { !$0.project.archived } ?? all[0]
        selected.workspace = self
    }

    func select(_ next: Space) {
        guard selected !== next else { return }
        if selected.git.browser?.sync.editing != nil,
           !confirm("离开冲突编辑器？", "切换项目将放弃尚未写入的编辑。磁盘上的合并状态保留。", action: "切换项目") { return }
        guard selected.flush() else { return }
        let floating = gitFloating && selected.project.gitVisible
        selected.deactivate()
        if floating { gitWindow?.hide() }
        selected = next
        if floating { next.project.gitVisible = true }
        UserDefaults.standard.set(next.id.uuidString, forKey: "lastProject")
        focusMode = false
        if next.editor != nil { inspectorHidden = false }
        next.activate()
        showGitWindow(focus: false)
    }

    func rebalanceScrollback(pressure: DispatchSource.MemoryPressureEvent? = nil) {
        if let pressure {
            scrollbackBudget = pressure.contains(.critical) ? 4_000 : pressure.contains(.warning) ? 20_000 : 80_000
        }
        let panes = spaces.flatMap { $0.panes.values }
        guard !panes.isEmpty else { return }
        let limit = min(10_000, max(1, scrollbackBudget / panes.count))
        for pane in panes { pane.limitScrollback(to: limit) }
    }

    func chooseFolder(moving target: Space? = nil) {
        let open = NSOpenPanel()
        open.canChooseDirectories = true
        open.canChooseFiles = false
        open.allowsMultipleSelection = false
        open.prompt = target == nil ? "添加项目" : "重新定位"
        guard open.runModal() == .OK, let directory = open.url else { return }
        add(directory, moving: target)
    }

    func add(_ directory: URL, moving target: Space? = nil) {
        let project = Project(directory: directory)
        guard project.accessible else { selected.message = "目录不可用，请检查文件夹或访问权限。"; return }
        if let existing = spaces.first(where: { $0.project.directory.standardizedFileURL.resolvingSymlinksInPath().path == project.path }) {
            if let target, existing !== target {
                guard confirm("目录已属于「\(existing.project.name)」", "原项目的记录和目录不会改变。是否切换到已有项目？", action: "前往项目") else { return }
            }
            if existing.project.archived {
                guard confirm("恢复「\(existing.project.name)」？", "该目录已经添加过。", action: "恢复项目") else { return }
                existing.project.archived = false
            }
            projectFilter = ""
            showArchive = false
            if existing === selected { existing.refreshAccess() } else { select(existing) }
            return
        }
        do {
            if let target {
                guard !target.git.writing else { selected.message = "请等待该项目的 Git 操作结束后再重新定位。"; return }
                let detail = "\(target.project.path)\n→ \(project.path)\n\n将重新建立 \(target.project.tabs.count) 个标签页，结束 \(target.runningCount) 个会话。灵感与任务会保留。"
                guard confirm("重新定位「\(target.project.name)」？", detail, action: "重新定位") else { return }
                try relocate(target, to: project.directory)
            } else {
                try store.save(project)
                let space = try Space(project: project, store: store)
                spaces.append(space)
                projectFilter = ""
                showArchive = false
                select(space)
            }
        } catch { selected.message = error.localizedDescription }
    }

    func relocate(_ target: Space, to directory: URL) throws {
        let next = directory.standardizedFileURL.resolvingSymlinksInPath().path
        guard !target.git.writing, target.git.browser?.sync.editing == nil else {
            throw UserError("请先完成当前 Git 操作。")
        }
        guard Project.accessible(next), !spaces.contains(where: { $0 !== target && $0.project.path == next }) else {
            throw UserError("目标目录不可用或已属于其他项目。")
        }
        guard target.flush() else { throw UserError("无法保存原项目，已取消重新定位。") }
        var updated = target.project
        updated.relocate(to: next)
        try store.save(updated)
        target.shutdown()
        target.project = updated
        target.git.repositories = []
        target.git.view = updated.gitView ?? GitViewState()
        target.git.lastBatch = nil
        target.git.problem = nil
        target.available = true
        if target === selected {
            target.deck.show(target, force: true)
            target.activate()
        }
    }

    func reauthorize(_ space: Space) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "重新授权"
        panel.message = "请选择原目录 \(space.project.path)。如果已移动，请使用「重新定位」。"
        panel.directoryURL = space.project.directory.deletingLastPathComponent()
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        guard directory.resolvingSymlinksInPath().path == space.project.directory.resolvingSymlinksInPath().path else {
            selected.message = "目录与原项目不同，请使用「重新定位」。"
            return
        }
        space.refreshAccess()
        if !space.available { selected.message = "目录仍不可用，请检查访问权限。" }
    }

    func archive(_ space: Space) {
        guard !space.project.isHome else { return }
        guard !space.git.writing else { selected.message = "请等待该项目的 Git 操作结束后再归档。"; return }
        guard confirm("归档「\(space.project.name)」？",
                      "将结束 \(space.runningCount) 个终端会话。项目文件和记录都会保留。", action: "归档"),
              space.flush() else { return }
        if space === selected, let other = spaces.first(where: { !$0.project.archived && $0 !== space }) {
            select(other)
        }
        guard space !== selected else { return }
        space.shutdown()
        space.project.archived = true
        _ = space.flush()
    }

    func newRecord(_ state: Entry.State, from overview: OverviewQuery? = nil) {
        if gitFloating { window?.makeKeyAndOrderFront(nil) }
        focusMode = false
        inspectorHidden = false
        selected.git.enlarged = false
        selected.begin(state, from: overview)
    }

    func showInspector() {
        if gitFloating { window?.makeKeyAndOrderFront(nil) }
        focusMode = false
        inspectorHidden = false
        selected.git.enlarged = false
        selected.editor?.preview = false
        if !selected.editingInspector { selected.notebookResult = nil }
        // A newly revealed sidebar must mount before it can observe a focus request.
        window?.contentView?.layoutSubtreeIfNeeded()
        selected.focusInspector += 1
    }

    func toggleFocusMode() {
        if selected.canvasOpen { selected.toggleCanvas() }
        focusMode.toggle()
        selected.focusTerminal()
    }

    func showProjects() {
        if gitFloating { window?.makeKeyAndOrderFront(nil) }
        focusMode = false
        sidebarHidden = false
        if (window?.frame.width ?? 1200) < 1040 {
            if selected.canvasOpen { selected.toggleCanvas() }
            inspectorHidden = true
        }
        window?.contentView?.layoutSubtreeIfNeeded()
        focusSearch += 1
    }

    func collapseInspector() {
        if !inspectorHidden && !selected.closeEditor(refocus: false) { return }
        inspectorHidden.toggle()
        selected.focusTerminal()
    }

    func canQuit() -> Bool {
        if spaces.contains(where: { $0.git.writing }) {
            let alert = NSAlert()
            alert.messageText = "Git 操作正在执行"
            alert.informativeText = "请等待操作结果，完成后再退出。"
            alert.runModal()
            return false
        }
        guard spaces.allSatisfy({ $0.flush() }) else {
            let alert = NSAlert()
            alert.messageText = "尚有内容未能写入本机"
            alert.informativeText = "已取消退出，请检查保存状态并重试。"
            alert.runModal()
            return false
        }
        let count = spaces.reduce(0) { $0 + $1.runningCount }
        return count == 0 || confirm("退出 Nextline？", "将结束 \(count) 个正在运行的终端会话。下次打开会恢复布局，启动新的 Shell。", action: "退出")
    }
}

@MainActor
@Observable final class Space: Identifiable {
    nonisolated let id: UUID
    @ObservationIgnored weak var workspace: Workspace?
    let store: Storage
    var project: Project {
        didSet {
            persist?.cancel()
            persist = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
                self?.saveProject()
            }
        }
    }
    var available: Bool
    var entries: [Entry]
    var batches: [ImportBatch]
    var editor: Editor?
    var groupPreview: Entry?
    var overviewOrigin: OverviewQuery?
    var expanded = false
    var canvasOpen: Bool { expanded && editor != nil }
    var focusInspector = 0
    var message: String? {
        didSet {
            dismiss?.cancel()
            if message != nil {
                dismiss = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    self?.message = nil
                }
            }
        }
    }
    var zoomed: UUID?
    var ended = Set<UUID>()
    var newOutput = Set<UUID>()
    var git = GitPanelModel()
    var importing: (source: Entry, editor: Editor?, expanded: Bool, overview: OverviewQuery?)?
    var importText = ""
    var importShortcut = 0
    var reviewing: ImportBatch? {
        didSet {
            reviewDelay?.cancel()
            guard let reviewing, reviewing.id == oldValue?.id else { return }
            let deadline = ContinuousClock.now + .milliseconds(300)
            reviewDelay = Task { [weak self] in
                do { try await Task.sleep(until: deadline) } catch { return }
                self?.saveReview()
            }
        }
    }
    var recentImport: [UUID]?
    var notebookResult: (ids: Set<UUID>, page: Project.Page, title: String)?
    @ObservationIgnored var panes: [UUID: ShellPane] = [:] {
        didSet { workspace?.rebalanceScrollback() }
    }
    @ObservationIgnored let deck = TerminalDeck()
    @ObservationIgnored private var persist: Task<Void, Never>?
    @ObservationIgnored private var reviewDelay: Task<Void, Never>?
    @ObservationIgnored private var dismiss: Task<Void, Never>?

    init(project: Project, store: Storage) throws {
        id = project.id
        self.project = project
        self.store = store
        available = project.accessible
        entries = try store.entries(in: project.id)
        batches = try store.batches(in: project.id)
        git.view = project.gitView ?? GitViewState()
    }

    var taskCount: Int { entries.filter { $0.state.isOpen && !$0.archived }.count }

    func refreshAccess() {
        let accessible = project.accessible
        guard available != accessible else { return }
        available = accessible
        if workspace?.selected === self { activate() }
    }

    func activate() {
        let accessible = project.accessible
        if available != accessible { available = accessible }
        if accessible {
            for pane in panes.values { pane.isHidden = false }
            git.start(project)
            if deck.window == nil { workspace?.window?.contentView?.layoutSubtreeIfNeeded() }
            if !editingInspector { focusTerminal(unlessEditing: true) }
        } else if !git.writing && git.browser?.sync.editing == nil {
            git.pause()
            git.repositories = []
        }
    }

    func deactivate() {
        git.pause()
        reviewing = nil
        for pane in panes.values { pane.isHidden = true }
    }

    @discardableResult
    func saveProject() -> Bool {
        do { try store.save(project); return true }
        catch { message = "项目保存失败 · \(error.localizedDescription)"; return false }
    }

    @discardableResult
    func flush() -> Bool {
        if project.gitView != git.view { project.gitView = git.view }
        persist?.cancel()
        return (editor?.flush() ?? true) && saveReview() && saveProject()
    }

    func shutdown() {
        git.pause()
        deck.reset()
        for pane in panes.values { pane.stop() }
        panes.removeAll()
        ended.removeAll()
        newOutput.removeAll()
        zoomed = nil
    }
}
