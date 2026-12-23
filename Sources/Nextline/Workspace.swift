import AppKit
import Observation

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
    var selected: Space
    var showArchive = false
    var sidebarHidden = false
    var inspectorHidden = false
    var focusMode = false
    var theme = AppTheme(rawValue: UserDefaults.standard.string(forKey: "appearance") ?? "") ?? .system {
        didSet {
            UserDefaults.standard.set(theme.rawValue, forKey: "appearance")
            NSApp.appearance = theme.appearance
        }
    }
    var projectFilter = ""
    var focusSearch = 0
    weak var window: NSWindow?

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
    }

    func select(_ next: Space) {
        guard selected !== next else { return }
        guard selected.flush() else { return }
        selected.deactivate()
        selected = next
        UserDefaults.standard.set(next.id.uuidString, forKey: "lastProject")
        focusMode = false
        if next.editor != nil { inspectorHidden = false }
        next.activate()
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
            if existing.project.archived {
                guard confirm("恢复「\(existing.project.name)」？", "该目录已经添加过。", action: "恢复项目") else { return }
                existing.project.archived = false
            }
            projectFilter = ""
            showArchive = false
            select(existing)
            return
        }
        do {
            if let target {
                let detail = "\(target.project.path)\n→ \(project.path)\n\n将重新建立 \(target.project.tabs.count) 个标签页，结束 \(target.runningCount) 个会话。灵感与任务会保留。"
                guard confirm("重新定位「\(target.project.name)」？", detail, action: "重新定位"), target.flush() else { return }
                target.shutdown()
                target.project.path = project.path
                target.project.includedRepos = []
                target.project.ignoredRepos = []
                target.available = true
                target.deck.show(target, force: true)
                target.activate()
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

    func archive(_ space: Space) {
        guard !space.project.isHome else { return }
        guard confirm("归档「\(space.project.name)」？",
                      "将结束 \(space.runningCount) 个终端会话。项目文件和记录都会保留。", action: "归档"),
              space.flush() else { return }
        if space === selected, let other = spaces.first(where: { !$0.project.archived && $0 !== space }) {
            select(other)
        }
        space.shutdown()
        space.project.archived = true
        _ = space.flush()
    }

    func newRecord(_ state: Entry.State) {
        focusMode = false
        inspectorHidden = false
        selected.git.enlarged = false
        selected.begin(state)
    }

    func showInspector() {
        focusMode = false
        inspectorHidden = false
        selected.git.enlarged = false
        selected.editor?.preview = false
        selected.focusInspector += 1
    }

    func toggleFocusMode() {
        if selected.canvasOpen { selected.toggleCanvas() }
        focusMode.toggle()
        selected.focusTerminal()
    }

    func showProjects() {
        focusMode = false
        sidebarHidden = false
        if (window?.frame.width ?? 1200) < 1040 {
            if selected.canvasOpen { selected.toggleCanvas() }
            inspectorHidden = true
        }
        focusSearch += 1
    }

    func collapseInspector() {
        if !inspectorHidden && !selected.closeEditor() { return }
        inspectorHidden.toggle()
        selected.focusTerminal()
    }

    func canQuit() -> Bool {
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
    var expanded = false
    var canvasOpen: Bool { expanded && editor != nil }
    var query = ""
    var focusInspector = 0
    var filter: Entry.State?
    var showArchived = false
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
    var importing: Entry?
    var importText = ""
    var reviewing: ImportBatch?
    var resultIDs: [UUID]?
    @ObservationIgnored var panes: [UUID: ShellPane] = [:]
    @ObservationIgnored let deck = TerminalDeck()
    @ObservationIgnored private var persist: Task<Void, Never>?
    @ObservationIgnored private var dismiss: Task<Void, Never>?

    init(project: Project, store: Storage) throws {
        id = project.id
        self.project = project
        self.store = store
        available = project.accessible
        entries = try store.entries(in: project.id)
        batches = try store.batches(in: project.id)
    }

    var taskCount: Int { entries.filter { $0.state.isOpen && !$0.archived }.count }

    func activate() {
        let accessible = project.accessible
        if available != accessible { available = accessible }
        if accessible {
            for pane in panes.values { pane.isHidden = false }
            git.start(project)
            if editor == nil { focusTerminal() }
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
