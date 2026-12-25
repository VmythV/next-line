import SwiftUI
import SwiftTerm

@main
struct Nextline {
    @MainActor static func main() {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--launch-shell" {
            guard chdir(CommandLine.arguments[2]) == 0 else { perror("Nextline"); exit(125) }
            let args = [strdup("/bin/zsh"), strdup("-il"), nil]
            _ = args.withUnsafeBufferPointer { execv("/bin/zsh", $0.baseAddress!) }
            perror("/bin/zsh")
            exit(127)
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var workspace: Workspace?
    var window: WorkspaceWindow?
    private var confirmedClose = false
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)

    func applicationDidFinishLaunching(_ notification: Notification) {
        pressure.setEventHandler { [weak self] in
            guard let self else { return }
            self.workspace?.rebalanceScrollback(pressure: self.pressure.data)
        }
        pressure.activate()
        do {
            let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                        appropriateFor: nil, create: true).appendingPathComponent("Nextline")
            let app = try Workspace(store: Storage(directory: directory))
            workspace = app
            NSApp.appearance = app.theme.appearance
            let visible = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1360, height: 900)
            let bounds = NSRect(x: 0, y: 0, width: min(1370, visible.width * 0.94), height: min(850, visible.height * 0.91))
            let window = WorkspaceWindow(contentRect: bounds,
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            self.window = window
            window.workspace = app
            app.window = window
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.title = "Nextline"
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.toolbarStyle = .unified
            window.minSize = NSSize(width: 820, height: 490)
            window.center()
            window.setFrameAutosaveName("Nextline.Window")
            let hosting = NSHostingView(rootView: Workbench(workspace: app).ignoresSafeArea())
            hosting.sizingOptions = []
            window.contentView = hosting
            NSApp.mainMenu = menu(app)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            app.selected.activate()
            app.backup()
            app.showGitWindow(focus: false)
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "无法打开本地数据，原文件已保留"
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard let space = workspace?.selected else { return }
        workspace?.backup()
        space.refreshAccess()
        if space.available { space.git.enqueue(space.git.repositories.map(\.id)) }
    }

    func applicationDidResignActive(_ notification: Notification) {
        workspace?.backup()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard workspace?.canQuit() != false else { return false }
        workspace?.gitWindow?.hide()
        confirmedClose = true
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        confirmedClose || workspace?.canQuit() != false ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        pressure.cancel()
        workspace?.spaces.forEach { $0.shutdown() }
    }

    private func menu(_ app: Workspace) -> NSMenu {
        let root = NSMenu()
        func group(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            item.submenu = NSMenu(title: title)
            root.addItem(item)
            return item.submenu!
        }
        let main = group("Nextline")
        main.addItem(withTitle: "关于 Nextline", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        main.addItem(.separator())
        main.addItem(withTitle: "隐藏 Nextline", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        main.addItem(withTitle: "退出 Nextline", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = group("项目")
        file.addItem(ActionItem("添加项目…", "o") { app.chooseFolder() })
        file.addItem(ActionItem("跨项目搜索…", "o", shift: true) { app.showOverview(.search) })
        file.addItem(ActionItem("今天要做", "0") { app.showOverview(.today) })
        file.addItem(.separator())
        file.addItem(ActionItem("记录灵感", "n") { app.newRecord(.draft) })
        file.addItem(ActionItem("新建任务", "n", shift: true) { app.newRecord(.todo) })
        file.addItem(ActionItem("完成记录", "\r") {
            guard let window = app.window, window.isKeyWindow, window.attachedSheet == nil, !window.composing,
                  !app.selected.terminalFocused, !app.selected.git.focused else { return }
            app.selected.closeEditor(complete: true)
        })
        let edit = group("编辑")
        for (title, name, key) in [("撤销", "undo:", "z"), ("重做", "redo:", "Z"), ("剪切", "cut:", "x"),
                                    ("复制", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(name), keyEquivalent: key)
        }
        let shell = group("终端")
        shell.addItem(ActionItem("新建标签页", "t") { app.selected.newTab() })
        shell.addItem(ActionItem("上一标签页", "[", shift: true) { app.selected.cycle(-1) })
        shell.addItem(ActionItem("下一标签页", "]", shift: true) { app.selected.cycle(1) })
        shell.addItem(.separator())
        shell.addItem(ActionItem("向右分屏", "") { app.selected.split(vertical: true) })
        shell.addItem(ActionItem("向下分屏", "") { app.selected.split(vertical: false) })
        shell.addItem(ActionItem("放大或还原窗格", "") { app.selected.toggleZoom() })
        shell.addItem(ActionItem("重新打开窗格", "") { app.selected.restart() })
        shell.addItem(ActionItem("关闭当前窗格", "") { app.selected.closePane() })
        let view = group("显示")
        view.addItem(ActionItem("项目栏", "1") { app.showProjects() })
        view.addItem(ActionItem("聚焦终端", "2") { if app.selected.canvasOpen { app.selected.toggleCanvas() }; app.selected.focusTerminal() })
        view.addItem(ActionItem("任务与灵感", "3") { app.showInspector() })
        view.addItem(ActionItem("Git 工具窗口", "9") { app.toggleGitShortcut() })
        view.addItem(ActionItem("专注模式", "f", shift: true) { app.toggleFocusMode() })
        let windows = group("窗口")
        NSApp.windowsMenu = windows
        windows.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        return root
    }
}

@MainActor
private final class ActionItem: NSMenuItem {
    let handler: () -> Void
    init(_ title: String, _ key: String, shift: Bool = false, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: key)
        if shift { keyEquivalentModifierMask = [.command, .shift] }
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { handler() }
}

@MainActor
final class WorkspaceWindow: NSWindow {
    weak var workspace: Workspace?
    var composing: Bool { (firstResponder as? NSTextInputClient)?.hasMarkedText() == true }
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let accepted = super.makeFirstResponder(responder)
        if accepted, let pane = responder as? LocalProcessTerminalView { workspace?.selected.focused(pane) }
        return accepted
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let app = workspace, attachedSheet == nil else { return super.performKeyEquivalent(with: event) }
        let space = app.selected
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        if flags.contains(.command), composing, [36, 76, 13, 34, 40].contains(event.keyCode) { return true }
        if flags == [.command, .shift], !space.terminalFocused, !space.git.focused,
           !app.inspectorHidden, !app.focusMode, !space.gitCoversTerminal,
           (event.keyCode == 34 && (space.editor?.entry.canSplit == true || space.importing != nil)) ||
           (event.keyCode == 36 && space.reviewing != nil) {
            if !event.isARepeat { space.importShortcut += 1 }
            return true
        }
        if flags == .command || flags == [.command, .shift], event.keyCode == 40, !app.gitFloating, space.git.focused,
           !space.terminalFocused, !(firstResponder is NSTextView), !space.git.targets.isEmpty {
            space.git.openBatch(flags.contains(.shift) ? .push : .commit)
            return true
        }
        if flags == .command && event.keyCode == 13 && (space.terminalFocused || space.editor != nil) {
            if space.terminalFocused { space.closePane() }
            else { space.closeEditor() }
            return true
        }
        if space.terminalFocused {
            if flags == [.command, .option], (123...126).contains(event.keyCode) { space.deck.focus(event.keyCode); return true }
            switch (flags, event.keyCode) {
            case (.command, 2): space.split(vertical: true)
            case ([.command, .shift], 2): space.split(vertical: false)
            case ([.command, .shift], 13): space.closePane(tabID: space.project.activeTab)
            case ([.command, .shift], 36): space.toggleZoom()
            case (.command, 40): space.currentPane?.terminal.clearScrollback()
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, attachedSheet == nil, let space = workspace?.selected {
            if event.keyCode == 53 && !composing && !space.terminalFocused {
                if space.git.focused && workspace?.gitFloating != true {
                    if space.git.enlarged && !space.needsEditorHeight() { space.git.enlarged = false } else { space.toggleGit() }
                    return
                }
                if space.canvasOpen { space.toggleCanvas(); return }
                if space.editor != nil { space.closeEditor(); return }
                if space.reviewing != nil { space.saveReview(close: true); return }
                if space.importing != nil { space.cancelImport(); return }
            }
            if space.terminalFocused, !composing, event.keyCode == 36, space.currentPane?.exited == true {
                space.restart()
                return
            }
        }
        super.sendEvent(event)
    }
}
