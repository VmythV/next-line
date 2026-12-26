import SwiftUI
import Testing
@testable import Nextline

@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["NEXTLINE_UI_TESTS"] == "1"))
@MainActor struct WindowTests {
    @Test func overviewInteractions() async throws { try await runWindow(.overview) }
    @Test func notebookInteractions() async throws { try await runWindow(.notebook) }
    @Test func windowAndSessions() async throws { try await runWindow(.workbench) }
}

private enum WindowScenario { case overview, notebook, workbench }

@MainActor private func runWindow(_ scenario: WindowScenario) async throws {
    _ = NSApplication.shared
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("Nextline-\(UUID().uuidString)")
    let home = base.appendingPathComponent("测试 项目")
    let other = base.appendingPathComponent("另一个项目")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    let original = ProcessInfo.processInfo.environment
    if let folder = original["NEXTLINE_CAPTURES"] {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }
    let savedAppearance = UserDefaults.standard.string(forKey: "appearance")
    let savedRenderer = UserDefaults.standard.object(forKey: "useMetal")
    let savedFloating = UserDefaults.standard.object(forKey: "gitFloating")
    let savedProject = UserDefaults.standard.string(forKey: "lastProject")
    UserDefaults.standard.set(false, forKey: "gitFloating")
    let initialAppearance = NSApp.appearance
    for key in ["ZDOTDIR", "HOME"] { setenv(key, base.path, 1) }
    defer {
        NSApp.appearance = initialAppearance
        UserDefaults.standard.set(savedAppearance, forKey: "appearance")
        UserDefaults.standard.set(savedRenderer, forKey: "useMetal")
        UserDefaults.standard.set(savedFloating, forKey: "gitFloating")
        UserDefaults.standard.set(savedProject, forKey: "lastProject")
        for key in ["ZDOTDIR", "HOME"] {
            if let value = original[key] { setenv(key, value, 1) } else { unsetenv(key) }
        }
        try? FileManager.default.removeItem(at: base)
    }
    let store = try Storage(directory: base)
    let model = try Workspace(store: store, home: home)
    let window = WorkspaceWindow(contentRect: NSRect(x: 60, y: 120, width: 1300, height: 760),
                                 styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.workspace = model
    model.window = window
    window.isReleasedWhenClosed = false
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    let view = NSHostingView(rootView: Workbench(workspace: model).ignoresSafeArea())
    view.sizingOptions = []
    window.contentView = view
    window.makeKeyAndOrderFront(nil)
    defer {
        model.gitWindow?.hide()
        model.spaces.forEach { $0.shutdown() }
        window.orderOut(nil)
    }
    func capture(_ filename: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["NEXTLINE_CAPTURES"] else { return }
        let host = model.gitWindow?.isVisible == true ? model.gitWindow! : window
        let view = host.attachedSheet?.attachedSheet?.contentView ?? host.attachedSheet?.contentView ?? host.contentView ?? view
        view.layoutSubtreeIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        // AppKit captures SwiftTerm's transparent glyphs without their backing color.
        if let background = model.selected.currentPane?.terminal.layer?.backgroundColor {
            let context = try #require(NSGraphicsContext(bitmapImageRep: rep)?.cgContext)
            context.setBlendMode(.destinationOver)
            context.setFillColor(background)
            context.fill(view.bounds)
        }
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(filename + ".png"))
    }

    let first = model.selected
    UserDefaults.standard.set(original["NEXTLINE_METAL"] == "1", forKey: "useMetal")
    if original["NEXTLINE_BENCHMARK"] == "1" {
        try await exerciseWorkbench(model, base: base, window: window)
        return
    }
    if let seconds = Int(original["NEXTLINE_LOAD_SECONDS"] ?? ""), (8...3600).contains(seconds) {
        _ = try await Git.run(other, ["init", "-b", "main"])
        model.add(other)
        try await Task.sleep(for: .milliseconds(600))
        try await exerciseLoad(model.selected, seconds: seconds)
        return
    }
    try "PROMPT='%F{cyan}%1~%f %F{green}❯%f '\n".write(to: base.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
    if original["NEXTLINE_TERMINAL_TESTS"] == "1" {
        model.add(other)
        try await exerciseTerminalFlow(model, window: window)
        return
    }
    model.theme = .dark
    first.activate()
    try await Task.sleep(for: .milliseconds(650))
    if scenario == .overview {
        try await exerciseOverview(model, window: window, project: other, capture: capture)
        return
    }
    if scenario == .notebook {
        try await exerciseNotebook(model, window: window, capture: capture)
        return
    }
    try capture("home")
    let pane = try #require(first.currentPane)
    #expect(pane.running)
    try await waitForCondition { window.firstResponder === pane.terminal }
    let widthWithSidebars = pane.bounds.width
    model.collapseInspector()
    try await waitForCondition { pane.bounds.width > widthWithSidebars + 100 }
    model.showInspector()
    try await waitForCondition { (window.firstResponder as? NSTextView)?.isFieldEditor == true }
    (window.firstResponder as? NSTextView)?.insertText("查任务", replacementRange: NSRange(location: 0, length: 0))
    try await waitForCondition { first.notebook.query == "查任务" }
    first.clearFilters()
    model.sidebarHidden = true
    first.focusTerminal()
    try await waitForCondition { first.terminalFocused && pane.bounds.width > widthWithSidebars + 100 }
    model.showProjects()
    try await waitForCondition { (window.firstResponder as? NSTextView)?.isFieldEditor == true }
    let projectField = try #require(window.firstResponder as? NSTextView)
    let projectFrame = try searchBounds(projectField)
    projectField.insertText("查项目", replacementRange: NSRange(location: 0, length: 0))
    try await waitForCondition { model.projectFilter == "查项目" }
    #expect(try searchBounds(projectField) == projectFrame)
    let projectRange = NSRange(location: 1, length: 2)
    projectField.setSelectedRange(projectRange)
    model.newRecord(.todo)
    try await waitForCondition { (window.firstResponder as? NSTextView)?.string == "" }
    try #require(first.closeEditor())
    try await waitForCondition { (window.firstResponder as? NSTextView)?.string == "查项目" }
    #expect((window.firstResponder as? NSTextView)?.selectedRange() == projectRange)
    model.projectFilter = ""
    first.focusTerminal()
    try await waitForCondition { window.firstResponder === pane.terminal }
    let untouched = String(decoding: pane.terminal.getBufferAsData(), as: UTF8.self)
    #expect(!untouched.contains("查任务") && !untouched.contains("查项目"))
    // The test window may be behind another app, which normally pauses SwiftTerm.
    pane.terminal.suspendsRenderingWhenNotVisible = false
    #expect(pane.terminal.isUsingMetalRenderer == (original["NEXTLINE_METAL"] == "1"))
    let pid = pane.terminal.process.shellPid
    pane.terminal.send(txt: "printf '\\e[32m✓\\e[0m NEXT_%s\\n' OK\r")
    try await Task.sleep(for: .milliseconds(350))
    let output = String(decoding: pane.terminal.getBufferAsData(), as: UTF8.self)
    #expect(output.contains("NEXT_OK"))
    func checkTheme(_ pane: ShellPane, dark: Bool) throws {
        let appearance = pane.terminal.effectiveAppearance
        #expect(appearance.bestMatch(from: [.darkAqua, .aqua]) == (dark ? .darkAqua : .aqua))
        let background = try #require(pane.terminal.layer?.backgroundColor)
        #expect(pane.layer?.backgroundColor == background)
        let rgb = try #require(NSColor(cgColor: background)?.usingColorSpace(.sRGB))
        #expect(dark ? rgb.brightnessComponent < 0.25 : rgb.brightnessComponent > 0.9)
        let text = try #require(pane.terminal.nativeForegroundColor.usingColorSpace(.sRGB))
        #expect(dark ? text.brightnessComponent > 0.8 : text.brightnessComponent < 0.25)
    }
    for theme in [AppTheme.light, .dark] {
        let renders = pane.terminal.diagnostics.renders
        model.theme = theme
        try await waitForCondition {
            pane.terminal.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == (theme == .dark ? .darkAqua : .aqua)
                && pane.terminal.diagnostics.renders > renders
        }
        try checkTheme(pane, dark: theme == .dark)
        #expect(pane.terminal.diagnostics.renders > renders)
        #expect(first.currentPane === pane)
        #expect(pane.terminal.process.shellPid == pid)
        #expect(String(decoding: pane.terminal.getBufferAsData(), as: UTF8.self).contains("NEXT_OK"))
        try capture("theme-" + theme.rawValue)
    }
    pane.terminal.suspendsRenderingWhenNotVisible = true
    window.orderOut(nil)
    try await Task.sleep(for: .milliseconds(100))
    model.theme = .light
    try await Task.sleep(for: .milliseconds(100))
    let hiddenRenders = pane.terminal.diagnostics.renders
    window.makeKeyAndOrderFront(nil)
    pane.terminal.suspendsRenderingWhenNotVisible = false
    try await Task.sleep(for: .milliseconds(250))
    try checkTheme(pane, dark: false)
    #expect(pane.terminal.diagnostics.renders > hiddenRenders)
    pane.terminal.suspendsRenderingWhenNotVisible = true
    let child = home.appendingPathComponent("inside")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
    pane.terminal.send(txt: "cd inside\r")
    try await Task.sleep(for: .milliseconds(150))
    #expect(pane.currentDirectory?.path == child.resolvingSymlinksInPath().path)
    first.split(vertical: true)
    try await Task.sleep(for: .milliseconds(200))
    #expect(first.currentPane?.currentDirectory?.path == child.resolvingSymlinksInPath().path)
    first.split(vertical: false)
    try await Task.sleep(for: .milliseconds(250))
    #expect(first.runningCount == 3)
    #expect(first.tab?.root.leaves.count == 3)
    #expect(first.currentPane?.terminal.process.shellPid != pid)
    try capture("split")
    first.toggleZoom()
    first.toggleZoom()
    let active = try #require(first.currentPane)
    active.terminal.send(txt: "printf 'PENDING_%s\\n' ")
    model.newRecord(.draft)
    let editor = try #require(first.editor)
    editor.binding(\.body).wrappedValue = "想法第一行\n\n- [ ] 试一下\n- [ ] 第二项"
    first.toggleCanvas()
    model.theme = .dark
    try await Task.sleep(for: .milliseconds(530))
    #expect(try store.entries(in: first.id).first?.body == editor.entry.body)
    try capture("canvas")
    for n in 1...10 {
        editor.binding(\.body).wrappedValue += " \(n)"
        try await Task.sleep(for: .milliseconds(100))
    }
    let partial = try #require(store.entries(in: first.id).first)
    #expect(partial.body.contains(" 6"))
    editor.binding(\.body).wrappedValue += "\n最后一行"
    model.add(other)
    try await Task.sleep(for: .milliseconds(400))
    #expect(model.selected.id != first.id)
    #expect(model.selected.runningCount == 1)
    #expect(model.selected.entries.isEmpty)
    model.theme = .light
    #expect(try store.entries(in: first.id).first?.body.hasSuffix("最后一行") == true)
    model.select(first)
    first.toggleCanvas()
    #expect(first.closeEditor(complete: true))
    try await Task.sleep(for: .milliseconds(400))
    #expect(pane.terminal.process.shellPid == pid)
    #expect(first.currentPane === active)
    for tile in first.panes.values { try checkTheme(tile, dark: false) }
    let privateBoard = NSPasteboard.withUniqueName()
    defer { privateBoard.releaseGlobally() }
    let originalIdea = try #require(first.entries.first)
    let bufferBeforeCopy = active.terminal.getBufferAsData()
    first.copyPrompt(originalIdea, to: privateBoard)
    let copied = try #require(privateBoard.string(forType: .string))
    #expect(copied.contains(originalIdea.body))
    #expect(!copied.contains(first.project.path))
    try first.saveTemplate("先规划 {{类型}} · {{项目}}\n{{标题}}\n{{正文}}")
    first.copyPrompt(originalIdea, to: privateBoard)
    let custom = try #require(privateBoard.string(forType: .string))
    #expect(custom.hasPrefix("先规划 灵感 · " + first.project.name))
    #expect(custom.contains(originalIdea.body))
    try first.saveTemplate(PromptTemplate.standard)
    #expect(active.terminal.getBufferAsData() == bufferBeforeCopy)
    #expect(window.firstResponder === active.terminal)
    active.terminal.send(txt: "OK\r")
    try await Task.sleep(for: .milliseconds(170))
    #expect(String(decoding: active.terminal.getBufferAsData(), as: UTF8.self).contains("PENDING_OK"))
    #expect(first.entries.count == 1)
    #expect(first.entries.first?.state == .idea)
    try capture("back")
    // Reattach a project whose terminal views were off-window for a theme change.
    let second = try #require(model.spaces.first { $0 !== first })
    model.select(second)
    try await Task.sleep(for: .milliseconds(180))
    model.theme = .dark
    try await Task.sleep(for: .milliseconds(400))
    let suspendedRenders = first.panes.mapValues { $0.terminal.diagnostics.renders }
    for tile in first.panes.values { tile.terminal.suspendsRenderingWhenNotVisible = false }
    model.select(first)
    try await Task.sleep(for: .milliseconds(380))
    for tile in first.panes.values {
        try checkTheme(tile, dark: true)
        #expect(tile.terminal.diagnostics.renders > suspendedRenders[tile.key, default: 0])
    }
    #expect(first.currentPane === active)
    #expect(pane.terminal.process.shellPid == pid)
    try capture("back-dark")
    model.theme = .light
    try await Task.sleep(for: .milliseconds(400))
    for tile in first.panes.values { tile.terminal.suspendsRenderingWhenNotVisible = true }
    model.newRecord(.draft)
    try await Task.sleep(for: .milliseconds(180))
    let writing = try #require(window.firstResponder as? NSTextView)
    let note = (1...180).map { "第 \($0) 段。当灵感从右栏切换到大画布再切回来，阅读位置和选区应当跟着同一段文字。" }.joined(separator: "\n")
    writing.insertText(note, replacementRange: NSRange(location: 0, length: 0))
    let selection = (note as NSString).range(of: "第 80 段")
    writing.setSelectedRange(selection)
    writing.scrollRangeToVisible(selection)
    try await Task.sleep(for: .milliseconds(160))
    func anchor() -> Int {
        writing.characterIndexForInsertion(at: NSPoint(x: 2, y: writing.visibleRect.minY + 9))
    }
    let start = anchor()
    let width = writing.bounds.width
    #expect(start > 0)
    first.toggleCanvas()
    try await Task.sleep(for: .milliseconds(180))
    #expect(writing.bounds.width > width)
    #expect(writing.selectedRange() == selection)
    #expect(abs(anchor() - start) < 60)
    first.toggleCanvas()
    try await Task.sleep(for: .milliseconds(180))
    #expect(window.firstResponder === writing)
    #expect(writing.selectedRange() == selection)
    #expect(anchor() == start)
    writing.undoManager?.undo()
    try await Task.sleep(for: .milliseconds(130))
    #expect(writing.string.isEmpty)
    #expect(first.editor?.entry.body.isEmpty == true)
    writing.undoManager?.redo()
    #expect(first.editor?.entry.body == note)
    writing.undoManager?.undo()
    first.toggleCanvas()
    try await Task.sleep(for: .milliseconds(150))
    first.newTab()
    try await Task.sleep(for: .milliseconds(150))
    #expect(first.currentPane?.running == false)
    model.toggleFocusMode()
    try await Task.sleep(for: .milliseconds(250))
    #expect(first.runningCount == 4)
    #expect(!first.canvasOpen)
    model.toggleFocusMode()
    #expect(first.closeEditor())
    first.cycle(-1)
    #expect(first.tab?.root.leaves.count == 3)
    let source = try #require(first.entries.first { $0.state == .idea })
    let regularFrame = window.frame
    window.setContentSize(NSSize(width: 820, height: 490))
    first.toggleGit()
    try await waitForCondition { first.git.focused }
    first.edit(source)
    try await waitForCondition { (window.firstResponder as? NSTextView)?.string == source.body }
    let compactEditor = try #require(window.firstResponder as? NSTextView)
    try await waitForCondition { compactEditor.visibleRect.height > 125 && !first.gitShowing() }
    #expect(first.project.gitVisible)
    try capture("editor-compact")
    first.toggleCanvas()
    try await Task.sleep(for: .milliseconds(175))
    #expect(compactEditor.visibleRect.height > 125 && compactEditor.bounds.width > 500)
    try capture("canvas-compact")
    let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
        charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
    window.sendEvent(escape)
    try await waitForCondition { !first.canvasOpen && window.firstResponder === compactEditor }
    let importShortcut = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "I",
        charactersIgnoringModifiers: "I", isARepeat: false, keyCode: 34))
    try #require(window.performKeyEquivalent(with: importShortcut))
    try await waitForCondition { first.importing?.source.id == source.id && (window.firstResponder as? NSTextView)?.string == "" }
    let raw = try #require(window.firstResponder as? NSTextView)
    raw.insertText("- [ ] 选择目录\n- [ ] 保存\n- [x] 跳过", replacementRange: NSRange(location: 0, length: 0))
    try await Task.sleep(for: .milliseconds(250))
    #expect(window.attachedSheet == nil)
    #expect(raw.visibleRect.height > 125)
    try capture("import-compact")
    window.setFrame(regularFrame, display: true)
    try await waitForCondition { first.gitShowing() }
    first.toggleGit()
    try await Task.sleep(for: .milliseconds(200))
    try #require(window.makeFirstResponder(raw))
    try capture("import")
    try #require(window.performKeyEquivalent(with: importShortcut))
    try await waitForCondition { first.reviewing?.items.count == 3 && first.importing == nil }
    #expect(first.reviewing?.items.map(\.selected) == [true, true, false])
    first.reviewing?.items[1].title = "写入 Markdown"
    first.reviewing?.items[0].selected = false
    try await Task.sleep(for: .milliseconds(250))
    try capture("review")
    first.toggleGit()
    window.setContentSize(NSSize(width: 820, height: 490))
    try await Task.sleep(for: .milliseconds(250))
    #expect(first.project.gitVisible && !first.gitShowing())
    try capture("review-compact")
    model.toggleGitShortcut()
    try await waitForCondition { first.git.focused && first.gitCoversTerminal }
    // Close and reopen before SwiftUI removes the docked view.
    model.toggleGitShortcut()
    #expect(!first.gitShowing())
    model.toggleGitShortcut()
    try await waitForCondition { first.git.focused && first.gitCoversTerminal && !first.git.focusRequested }
    model.toggleGitShortcut()
    try await waitForCondition { !first.gitShowing() && !first.gitCoversTerminal && !first.git.focused }
    // A pending inspector request must not steal focus from the enlarged Git panel.
    model.showInspector()
    model.toggleGitShortcut()
    try await waitForCondition { first.git.focused && first.gitCoversTerminal }
    model.toggleGitShortcut()
    try await waitForCondition { !first.git.focused && !first.gitShowing() }
    try await click(window, 598, 204)
    let candidate = try #require(window.firstResponder as? NSTextView)
    try #require(candidate.string == "选择目录")
    let titleRange = NSRange(location: 1, length: 2)
    candidate.setSelectedRange(titleRange)
    model.toggleGitShortcut()
    try await waitForCondition { first.git.focused && first.gitCoversTerminal }
    model.toggleGitShortcut()
    try await waitForCondition { !first.git.focused && (window.firstResponder as? NSTextView)?.string == "选择目录" }
    let restored = try #require(window.firstResponder as? NSTextView)
    try #require(restored.selectedRange() == titleRange)
    restored.insertText("定目", replacementRange: restored.selectedRange())
    try await waitForCondition { first.reviewing?.items.first?.title == "选定目录" }
    // Close while the newly mounted tool is still waiting to take focus.
    model.toggleGitShortcut()
    window.contentView?.layoutSubtreeIfNeeded()
    first.toggleGit()
    await Task.yield()
    #expect(!first.gitShowing() && !first.git.focusRequested && !first.git.focused)
    #expect((window.firstResponder as? NSTextView)?.string == "选定目录")
    let terminal = try #require(first.currentPane?.terminal)
    #expect(!String(decoding: terminal.getBufferAsData(), as: UTF8.self).contains("定目"))
    window.setFrame(regularFrame, display: true)
    #expect(window.attachedSheet == nil)
    model.add(other)
    #expect(model.spaces.count == 2)
    #expect(model.selected.batches.isEmpty)
    try await exerciseCommit(model, window: window, capture: capture)
    try await exerciseMultipleRepositories(model, at: base.appendingPathComponent("NoteKit"), window: window, capture: capture)
    try await exerciseSync(model, at: base.appendingPathComponent("NoteKit Sync"), window: window, capture: capture)
    try await exerciseRebase(model, at: base.appendingPathComponent("NoteKit Rebase"), window: window, capture: capture)
    model.select(first)
    let pending = try #require(store.batches(in: first.id).first)
    #expect(pending.items.filter(\.selected).map(\.title) == ["写入 Markdown"])
    first.openImport(source)
    try await waitForCondition { first.deck.window === window && first.reviewing?.id == pending.id && !first.terminalFocused }
    try await Task.sleep(for: .milliseconds(150))
    try #require(!first.terminalFocused && !first.git.focused)
    let confirmImport = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
        charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    try #require(window.performKeyEquivalent(with: confirmImport))
    try await waitForCondition { first.reviewing == nil && first.recentImport?.count == 1 }
    #expect(first.taskCount == 1)
    #expect(first.entries.first { $0.state == .todo }?.source == source.id)
    #expect(first.entries.first { $0.id == source.id }?.state == .decomposed)
    #expect(active.terminal.process.running)
    try await Task.sleep(for: .milliseconds(420))
    for tile in first.panes.values { try checkTheme(tile, dark: false) }
    try capture("receipt")
    first.showImported(try #require(first.recentImport))
    try await Task.sleep(for: .milliseconds(200))
    try capture("imported")
    let task = try #require(first.entries.first { $0.state == .todo })
    first.edit(task)
    let taskEditor = try #require(first.editor)
    taskEditor.organize(priority: .high, tags: ["导出", "Markdown"], today: true)
    model.showOverview(.today)
    try await waitForCondition { window.attachedSheet != nil }
    try await Task.sleep(for: .milliseconds(410))
    try capture("today")
    model.overview = nil
    try await waitForCondition { window.attachedSheet == nil }
    #expect(first.editor === taskEditor)
    #expect(try store.entries(in: first.id).first { $0.id == task.id }?.priority == .high)
    taskEditor.binding(\.body).wrappedValue = "## 新说明\n\(home.path)\nhttps://user:fakePassword@example.invalid/p?token=secret"
    taskEditor.binding(\.acceptance).wrappedValue = [.init(text: "不覆盖原文件")]
    first.copyPrompt(task, to: privateBoard)
    let taskPrompt = try #require(privateBoard.string(forType: .string))
    #expect(taskPrompt.contains("## 新说明") && taskPrompt.contains("不覆盖原文件"))
    #expect(!taskPrompt.contains("fakePassword") && !taskPrompt.contains("secret") && !taskPrompt.contains(home.path))
    #expect(try store.entries(in: first.id).first { $0.id == task.id }?.body == taskEditor.entry.body)
    #expect(first.closeEditor())
    first.clearFilters()
    let elsewhere = try #require(model.spaces.first { $0 !== first && !$0.project.archived })
    model.select(elsewhere)
    model.newRecord(.draft)
    let unsaved = try #require(elsewhere.editor)
    unsaved.binding(\.body).wrappedValue = "保留尚未离开的草稿"
    model.showOverview(.search)
    try await waitForCondition { (window.attachedSheet?.firstResponder as? NSTextView)?.isFieldEditor == true }
    let field = try #require(window.attachedSheet?.firstResponder as? NSTextView)
    field.insertText("#Markdown 不覆盖", replacementRange: NSRange(location: 0, length: 0))
    try await Task.sleep(for: .milliseconds(360))
    try capture("global-search")
    field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    try await waitForCondition { window.attachedSheet == nil && model.selected === first && first.editor?.entry.id == task.id }
    #expect(try store.entries(in: elsewhere.id).first { $0.id == unsaved.entry.id }?.body == unsaved.entry.body)
    #expect(first.closeEditor())
    try await waitForCondition { (window.attachedSheet?.firstResponder as? NSTextView)?.string == "#Markdown 不覆盖" }
    model.overview = nil
    try await waitForCondition { window.attachedSheet == nil }
    #expect(first.flush())
    let saved = try store.projects().first
    #expect(saved?.tabs == first.project.tabs)
    first.shutdown()
    #expect(first.deck.subviews.isEmpty)
    first.activate()
    first.deck.show(first)
    try await Task.sleep(for: .milliseconds(300))
    #expect(first.runningCount == 3)
    #expect(first.currentPane?.terminal.process.shellPid != pid)

    let reopened = try Workspace(store: Storage(directory: base), home: home)
    #expect(reopened.theme == .light)
    reopened.theme = .system
    #expect(NSApp.appearance == nil)
    let fresh = reopened.selected
    #expect(fresh.id == first.id)
    #expect(fresh.taskCount == 1)
    let content = NSHostingView(rootView: Workbench(workspace: reopened).ignoresSafeArea())
    content.sizingOptions = []
    window.workspace = reopened
    window.contentView = content
    reopened.window = window
    fresh.activate()
    defer { reopened.spaces.forEach { $0.shutdown() } }
    try await Task.sleep(for: .milliseconds(400))
    let tiles = try #require(fresh.tab?.root.leaves.compactMap { fresh.panes[$0] })
    try #require(tiles.count == 3)
    #expect(fresh.runningCount == 3)
    func checkFrames() {
        let frames = tiles.map { fresh.deck.convert($0.bounds, from: $0) }
        #expect(frames.allSatisfy { $0.width > 100 && $0.height > 70 })
        #expect(abs(frames[0].width - frames[1].width) < 2)
        #expect(abs(frames[1].height - frames[2].height) < 2)
        #expect(!frames[0].intersects(frames[1]))
        #expect(!frames[1].intersects(frames[2]))
    }
    checkFrames()
    fresh.toggleGit()
    fresh.git.enlarged = true
    try await Task.sleep(for: .milliseconds(150))
    fresh.toggleGit()
    try await Task.sleep(for: .milliseconds(250))
    checkFrames()
    try await exerciseMovingProjects(reopened, base: base)
    try await exerciseTerminalFlow(reopened, window: window)
}

@MainActor
private func exerciseMovingProjects(_ model: Workspace, base: URL) async throws {
    let fm = FileManager.default
    let first = base.appendingPathComponent("甲/中文 项目")
    let second = base.appendingPathComponent("乙/中文 项目")
    let alias = base.appendingPathComponent("快捷入口")
    let moved = base.appendingPathComponent("移动 后的项目")
    for directory in [first, second] { try fm.createDirectory(at: directory, withIntermediateDirectories: true) }
    try fm.createSymbolicLink(at: alias, withDestinationURL: first)
    try await initializeGitFixture(first)
    let count = model.spaces.count
    model.add(first)
    let a = model.selected
    try await waitForCondition { a.currentPane?.currentDirectory?.path == a.project.path && a.git.activeRepo?.worktree != nil }
    let pane = try #require(a.currentPane)
    let repo = try #require(a.git.activeRepo)
    a.project.gitDrafts[repo.draftKey] = "原仓库草稿"
    a.project.gitAliases = [repo.id: "笔记"]
    pane.terminal.send(txt: "pwd\r")
    try await waitForCondition { String(decoding: pane.terminal.getBufferAsData(), as: UTF8.self).contains("甲/中文 项目") }
    model.add(alias)
    #expect(model.selected === a)
    #expect(model.spaces.count == count + 1)
    for directory in [first, second] {
        model.add(directory)
        model.newRecord(.draft)
        let editor = try #require(model.selected.editor)
        editor.binding(\.body).wrappedValue = directory.deletingLastPathComponent().lastPathComponent
        #expect(model.selected.closeEditor(complete: true))
    }
    let b = model.selected
    #expect(a !== b && a.project.name == b.project.name)
    #expect(model.spaces.count == count + 2)
    try await waitForCondition { b.currentPane?.currentDirectory?.path == b.project.path }
    let bPID = b.currentPane?.terminal.process.shellPid
    let source = try #require(a.entries.first)
    let batch = ImportBatch(snapshot: source, items: [Candidate(title: "接续导入")], existing: [])
    try a.saveBatch(batch)
    let tabs = a.project.tabs
    try fm.moveItem(at: first, to: moved)
    model.select(a)
    #expect(!a.available)
    a.newTab()
    #expect(a.project.tabs == tabs)
    #expect(a.currentPane === pane)
    #expect(a.git.repositories.isEmpty)
    #expect(throws: UserError.self) { try model.relocate(a, to: second) }
    #expect(a.currentPane === pane)
    try model.relocate(a, to: moved)
    try await waitForCondition { a.currentPane?.currentDirectory?.path == moved.resolvingSymlinksInPath().path && a.git.activeRepo?.worktree != nil }
    let newRepo = try #require(a.git.activeRepo)
    #expect(a.project.gitDrafts[newRepo.draftKey] == "原仓库草稿")
    #expect(a.project.repoName(newRepo) == "笔记")
    #expect(a.currentPane !== pane)
    #expect(a.project.tabs == tabs)
    #expect(b.currentPane?.terminal.process.shellPid == bPID)
    let store = try Storage(directory: base)
    let recovered = try #require(store.projects().first { $0.id == a.id })
    #expect(recovered.path == moved.resolvingSymlinksInPath().path)
    #expect(try store.entries(in: a.id).map(\.body) == ["甲"])
    #expect(try store.entries(in: b.id).map(\.body) == ["乙"])
    #expect(try store.batches(in: a.id).first?.id == batch.id)
    #expect(try store.batches(in: b.id).isEmpty)
}

@MainActor
func waitForCondition(poll: Duration = .milliseconds(20), _ ready: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let deadline = ContinuousClock.now + .seconds(6)
    while !ready() && ContinuousClock.now < deadline { try await Task.sleep(for: poll) }
    try #require(ready(), sourceLocation: sourceLocation)
}

@MainActor
private func exerciseTerminalFlow(_ model: Workspace, window: WorkspaceWindow) async throws {
    let space = model.selected
    try await waitForCondition { space.currentPane?.currentDirectory != nil && space.terminalFocused }
    let first = try #require(space.currentPane)
    let start = try #require(space.tab)
    space.project.tabs[0].title = "开发"
    space.newTab()
    try await waitForCondition { space.currentPane?.currentDirectory?.path == space.project.path }
    let second = try #require(space.tab)
    space.newTab()
    try await waitForCondition { space.currentPane?.currentDirectory?.path == space.project.path }
    let third = try #require(space.tab)
    #expect(space.moveTab(third.id, to: start.id))
    #expect(space.project.tabs.map(\.id) == [third.id, start.id, second.id])
    #expect(space.project.activeTab == third.id)
    space.showTab(start.id)
    try await waitForCondition { window.firstResponder === first.terminal }
    first.terminal.send(txt: "printf 'SAFE_%s\\n' ")
    func splitKey(down: Bool) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: down ? [.command, .shift] : .command,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: down ? "D" : "d",
            charactersIgnoringModifiers: down ? "D" : "d", isARepeat: false, keyCode: 2))
    }
    let splitRight = try splitKey(down: false)
    try #require(window.performKeyEquivalent(with: splitRight))
    let upper = try #require(space.currentPane)
    try await waitForCondition { upper.currentDirectory != nil && window.firstResponder === upper.terminal }
    upper.terminal.send(txt: "/bin/cat\r")
    try await waitForCondition { upper.currentDirectory == nil && upper.running }
    upper.terminal.pasteText("中文粘贴")
    try await waitForCondition { String(decoding: upper.terminal.getBufferAsData(), as: UTF8.self).contains("中文粘贴") }
    #expect(!String(decoding: first.terminal.getBufferAsData(), as: UTF8.self).contains("中文粘贴"))
    let splitDown = try splitKey(down: true)
    try #require(window.performKeyEquivalent(with: splitDown))
    let lower = try #require(space.currentPane)
    try await waitForCondition { lower.currentDirectory?.path == space.project.path && window.firstResponder === lower.terminal }
    lower.terminal.send(txt: "/bin/cat\r")
    try await waitForCondition { lower.currentDirectory == nil && lower.running }
    try #require(window.makeFirstResponder(upper.terminal))
    let controlC = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{3}",
        charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8))
    window.sendEvent(controlC)
    try await waitForCondition { upper.currentDirectory != nil }
    #expect(lower.currentDirectory == nil && lower.running)
    #expect(first.running)
    lower.terminal.send(txt: "\u{3}")
    try await waitForCondition { lower.currentDirectory != nil }
    try #require(window.makeFirstResponder(first.terminal))
    space.deck.focus(124)
    #expect(space.currentPane === upper || space.currentPane === lower)
    space.deck.focus(123)
    #expect(window.firstResponder === first.terminal)
    let pids = space.panes.mapValues { $0.terminal.process.shellPid }
    var asked = false
    space.closePane(tabID: start.id) { title, detail, _ in
        asked = true
        #expect(title.contains("开发") && detail.contains("3 个运行中的会话") && detail.contains("窗格 3"))
        return false
    }
    #expect(asked && space.project.tabs.count == 3)
    model.rebalanceScrollback(pressure: .critical)
    #expect(space.panes.values.allSatisfy { $0.scrollback < 10_000 })
    model.rebalanceScrollback(pressure: .normal)
    let allPanes = model.spaces.flatMap { $0.panes.values }
    let normalLimit = min(10_000, 80_000 / allPanes.count)
    #expect(allPanes.allSatisfy { $0.scrollback == normalLimit })
    #expect(pids == space.panes.mapValues { $0.terminal.process.shellPid })
    first.terminal.send(txt: "UNCHANGED\r")
    try await waitForCondition { String(decoding: first.terminal.getBufferAsData(), as: UTF8.self).contains("SAFE_UNCHANGED") }
    first.terminal.send(txt: "command __nextline_missing_cli; printf 'MISSING_RC=%s\\n' $?\r")
    try await waitForCondition { String(decoding: first.terminal.getBufferAsData(), as: UTF8.self).contains("MISSING_RC=127") }
    first.terminal.send(txt: "printf '\\033[?1049h\\033[2J\\033[H中🙂A'; /bin/cat\r")
    try await waitForCondition { first.terminal.terminalContentSnapshot(region: .viewport)?.bufferKind == .alt && first.currentDirectory == nil }
    let frame = try #require(first.terminal.terminalContentSnapshot(region: .viewport))
    let row = try #require(frame.rows.first)
    try #require(row.cells.count > 5)
    #expect(row.cells[0].text == "中" && row.cells[0].width == 2)
    #expect(row.cells[2].text == "🙂" && row.cells[2].width == 2)
    #expect(row.cells[4].text == "A" && frame.cursorColumn == 5)
    if let screen = NSScreen.screens.first(where: { $0.backingScaleFactor != window.backingScaleFactor }) {
        let origin = window.frame
        let scale = window.backingScaleFactor
        var other = origin
        other.origin = CGPoint(x: screen.visibleFrame.midX - origin.width / 2, y: screen.visibleFrame.midY - origin.height / 2)
        first.terminal.suspendsRenderingWhenNotVisible = false
        for (destination, expectedScale) in [(other, screen.backingScaleFactor), (origin, scale)] {
            let renders = first.terminal.diagnostics.renders
            window.setFrame(destination, display: true)
            try await waitForCondition { window.backingScaleFactor == expectedScale && first.terminal.diagnostics.renders > renders }
            try await Task.sleep(for: .milliseconds(150))
            let view = try #require(first.terminal.terminalContentSnapshot(region: .viewport))
            #expect(view.rows.first?.text.hasPrefix("中🙂A") == true)
            #expect(view.cursorColumn == 5)
            #expect(first.terminal.process.shellPid == pids[first.key])
            print("Display scale=\(window.backingScaleFactor)x terminal grid=\(view.dimensions.cols)x\(view.dimensions.rows)")
        }
        first.terminal.suspendsRenderingWhenNotVisible = true
    }
    let root = space.tab?.root
    space.toggleZoom()
    try await waitForCondition { (first.terminal.terminalContentSnapshot(region: .viewport)?.dimensions.cols ?? 0) > frame.dimensions.cols }
    space.toggleZoom()
    try await waitForCondition { first.terminal.terminalContentSnapshot(region: .viewport)?.dimensions.cols == frame.dimensions.cols }
    #expect(space.tab?.root == root)
    #expect(pids == space.panes.mapValues { $0.terminal.process.shellPid })
    if first.terminal.isUsingMetalRenderer {
        try first.terminal.setUseMetal(false)
        #expect(!first.terminal.isUsingMetalRenderer)
        #expect(first.terminal.process.shellPid == pids[first.key])
        #expect(first.terminal.terminalContentSnapshot(region: .viewport)?.bufferKind == .alt)
    }
    first.terminal.send(txt: "\u{3}")
    try await waitForCondition { first.currentDirectory != nil }
    first.terminal.send(txt: "printf '\\033[?1049l'\r")
    try await waitForCondition { first.terminal.terminalContentSnapshot(region: .viewport)?.bufferKind == .normal }

    window.miniaturize(nil)
    try await waitForCondition { window.isMiniaturized }
    try await Task.sleep(for: .milliseconds(400))
    let hiddenFrames = first.terminal.diagnostics.renders
    first.terminal.send(txt: "printf 'WHILE_%s\\n' HIDDEN\r")
    try await waitForCondition { String(decoding: first.terminal.getBufferAsData(), as: UTF8.self).contains("WHILE_HIDDEN") }
    try await Task.sleep(for: .milliseconds(180))
    #expect(first.terminal.diagnostics.renders == hiddenFrames)
    window.deminiaturize(nil)
    window.makeKeyAndOrderFront(nil)
    first.terminal.suspendsRenderingWhenNotVisible = false
    try await waitForCondition { !window.isMiniaturized && first.terminal.diagnostics.renders > hiddenFrames }
    first.terminal.suspendsRenderingWhenNotVisible = true
    try #require(window.makeFirstResponder(first.terminal))

    model.newRecord(.draft)
    try await waitForCondition { window.firstResponder is NSTextView }
    let writing = try #require(window.firstResponder as? NSTextView)
    let noSelection = NSRange(location: NSNotFound, length: 0)
    writing.setMarkedText("xuan", selectedRange: NSRange(location: 4, length: 0), replacementRange: noSelection)
    try #require(window.composing)
    let complete = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
        charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    #expect(window.performKeyEquivalent(with: complete))
    #expect(space.editor?.entry.body == "")
    writing.insertText("选字确认", replacementRange: noSelection)
    try await waitForCondition { !window.composing && space.editor?.entry.body == "选字确认" }
    #expect(space.closeEditor(complete: true))
    try await waitForCondition { window.firstResponder === first.terminal }
    let savedIdea = try #require(space.entries.first { $0.body == "选字确认" })
    let pendingBatch = ImportBatch(snapshot: savedIdea, items: [Candidate(title: "关闭来源终端")], existing: space.entries)
    try space.saveBatch(pendingBatch)
    first.terminal.send(txt: "exit 7\r")
    try await waitForCondition { first.exited }
    let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
        charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    window.sendEvent(enter)
    try await waitForCondition { space.currentPane !== first && space.currentPane?.currentDirectory != nil }
    #expect(space.currentPane?.terminal.process.shellPid != pids[first.key])
    #expect(lower.terminal.process.shellPid == pids[lower.key])
    #expect(upper.terminal.process.shellPid == pids[upper.key])
    try #require(space.flush())
    let saved = try #require(space.store.projects().first { $0.id == space.id })
    #expect(saved.tabs.map(\.title) == ["终端 3", "开发", "终端 2"])
    #expect(saved.tabs == space.project.tabs && saved.activeTab == start.id)

    for pane in space.panes.values { pane.terminal.send(txt: "exit\r") }
    try await waitForCondition { space.panes.values.allSatisfy(\.exited) }
    for tab in space.project.tabs { space.closePane(tabID: tab.id) }
    #expect(space.project.activeTab == nil && space.project.tabs.isEmpty)
    #expect(space.panes.isEmpty && space.runningCount == 0)
    model.newRecord(.todo)
    space.editor?.binding(\.title).wrappedValue = "无终端时仍可记录"
    #expect(space.closeEditor(complete: true))
    #expect(space.entries.contains { $0.title == "无终端时仍可记录" })
    #expect(space.flush())
    let closed = try #require(space.store.projects().first { $0.id == space.id })
    #expect(closed.tabs.isEmpty)
    let recovered = try Space(project: closed, store: space.store)
    recovered.openImport(savedIdea)
    recovered.reviewing?.items[0].title = "关闭来源终端后继续导入"
    let review = try #require(recovered.reviewing)
    try recovered.importTasks(review)
    try recovered.importTasks(review)
    #expect(recovered.entries.filter { $0.source == savedIdea.id }.map(\.title) == ["关闭来源终端后继续导入"])
}

@MainActor
private func exerciseCommit(_ model: Workspace, window: NSWindow, capture: (String) throws -> Void) async throws {
    let space = model.selected
    let git = space.git
    let root = space.project.directory
    try await initializeGitFixture(root)
    let code = root.appendingPathComponent("Export.swift")
    let original = """
    struct Export {
        var title = "导出"
        var formats = ["Markdown"]
        var folder = "Notes"
        var preserveLinks = true
        var includeImages = false
        var includeTags = true
        var includeDrafts = false
        var useSubfolders = true
        var overwrite = false
        var debug = false
    }
    """
    try original.write(to: code, atomically: true, encoding: .utf8)
    _ = try await Git.run(root, ["add", "Export.swift"])
    _ = try await Git.run(root, ["commit", "-m", "初始版本"])
    let updated = original.replacingOccurrences(of: "导出", with: "批量导出")
    try updated.replacingOccurrences(of: "debug = false", with: "debug = true").write(to: code, atomically: true, encoding: .utf8)
    try "使用说明".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    git.start(space.project)
    space.toggleGit()
    func waitFor(_ ready: () -> Bool) async throws {
        for _ in 0..<100 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(ready(), "Git did not settle: \(git.problem ?? git.preview)")
    }
    try await waitFor { git.activeRepo?.changes.count == 2 }
    let repo = try #require(git.activeRepo)
    let change = try #require(repo.changes.first { $0.path == code.lastPathComponent })
    git.show(repo, change, staged: false)
    try await waitFor { git.displayedDiff?.hunks.count == 2 }
    space.toggleGit()
    space.toggleGit()
    try await waitFor {
        git.focused && !git.focusRequested && !space.terminalFocused && git.displayedDiff?.hunks.count == 2
    }
    let diff = try #require(git.displayedDiff)
    git.sideBySide = true
    try await Task.sleep(for: .milliseconds(230))
    try capture("git-columns")
    git.ignoreWhitespace = true
    try await waitFor { git.displayedDiff?.ignoringWhitespace == true }
    #expect(git.displayedDiff?.hunks == [])
    git.ignoreWhitespace = false
    git.sideBySide = false
    try await waitFor { git.displayedDiff?.hunks.count == 2 }
    let line = try #require(diff.hunks.first)
    git.write(repo) { try await Git.changeHunk(repo, change: change, unstage: false, preview: diff, line: line) }
    try await waitFor { !git.busy && git.displayedDiff?.hunks.count == 1 && git.selectedChange?.staged == true }
    let pane = try #require(space.currentPane)
    pane.terminal.suspendsRenderingWhenNotVisible = false
    defer { pane.terminal.suspendsRenderingWhenNotVisible = true }
    try capture("git-changes")
    let renders = pane.terminal.diagnostics.renders
    model.theme = .dark
    try await waitFor {
        pane.terminal.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua &&
            pane.terminal.diagnostics.renders > renders
    }
    #expect(pane.terminal.layer?.backgroundColor == pane.layer?.backgroundColor)
    try capture("git-dark")
    model.theme = .light
    space.project.gitDrafts[repo.draftKey] = "增加批量导出入口"
    space.project.gitDrafts["other"] = "另一个工作树"
    let shortcut = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "k",
        charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40))
    try #require(git.focused && !space.terminalFocused)
    try #require(window.performKeyEquivalent(with: shortcut))
    try await waitFor { window.attachedSheet != nil && git.batch?.phase == .review }
    try await Task.sleep(for: .milliseconds(300))
    try capture("git-commit")
    let batch = try #require(git.batch)
    let row = try #require(batch.rows.first)
    let sheet = try #require(window.attachedSheet)
    let messageEditor = try #require(sheet.firstResponder as? NSTextView)
    let selection = (messageEditor.string as NSString).range(of: "导出")
    try #require(selection.location != NSNotFound)
    messageEditor.setMarkedText("daochu", selectedRange: NSRange(location: 6, length: 0), replacementRange: selection)
    try #require(messageEditor.hasMarkedText())
    let submit = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: 0, windowNumber: sheet.windowNumber, context: nil, characters: "\r",
        charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    _ = sheet.performKeyEquivalent(with: submit)
    #expect(git.batch === batch && !git.writing && git.lastBatch == nil)
    messageEditor.insertText("导出", replacementRange: NSRange(location: NSNotFound, length: 0))
    try await waitFor { !messageEditor.hasMarkedText() && space.project.gitDrafts[repo.draftKey] == "增加批量导出入口" }
    #expect(await Git.status(root).head == repo.head)
    _ = try await Git.run(root, ["add", "--", "README.md"])
    batch.execute(in: space)
    try await waitFor { !git.busy }
    #expect(row.issue?.contains("README.md") == true)
    #expect(git.lastBatch == nil)
    #expect(space.project.gitDrafts[repo.draftKey] == "增加批量导出入口")
    #expect(try space.store.projects().first { $0.id == space.id }?.gitDrafts[repo.draftKey] == "增加批量导出入口")
    try capture("git-stale")
    batch.prepare(refresh: true)
    try await waitFor { !git.busy && row.commit?.repo.stagedChanges.count == 2 }
    try await Task.sleep(for: .milliseconds(350))
    try #require(window.attachedSheet != nil)
    try capture("git-refreshed")
    let refreshed = try #require(row.commit)
    let readme = try #require(refreshed.repo.changes.first { $0.path == "README.md" })
    batch.unstage(readme, in: row, git: git)
    try await waitFor { !git.busy && row.commit?.repo.stagedChanges.count == 1 }
    for (name, value) in [("gpg.format", "openpgp"), ("gpg.openpgp.program", "/usr/bin/false"), ("commit.gpgsign", "true")] {
        _ = try await Git.run(root, ["config", "--local", name, value])
    }
    batch.execute(in: space)
    try await waitFor { !git.busy }
    #expect(row.state == .failed && row.result == nil)
    #expect(space.project.gitDrafts[repo.draftKey] == "增加批量导出入口")
    #expect(await Git.status(root).head == repo.head)
    _ = try await Git.run(root, ["config", "--local", "commit.gpgsign", "false"])
    batch.retry(git)
    try await waitFor { !git.busy && git.batch?.phase == .review }
    let retry = try #require(git.batch)
    retry.execute(in: space)
    try await waitFor { !git.busy && git.lastBatch === retry && window.attachedSheet == nil }
    #expect(retry.rows.first?.result?.verified == true)
    #expect(space.project.gitDrafts == ["other": "另一个工作树"])
    #expect(try await Git.text(root, ["show", "HEAD:Export.swift"]) == updated)
    #expect(git.activeRepo?.changes.count == 2)
    let result = try #require(retry.rows.first?.result)
    git.batch = retry
    try await waitFor { window.attachedSheet != nil }
    let previousSheet = window.attachedSheet
    git.openHistory(result)
    try await waitFor {
        git.browser?.commits.first?.oid == result.id && window.attachedSheet != nil && window.attachedSheet !== previousSheet
    }
    #expect(git.browser?.selectedID == git.browser?.commits.first?.id)
    git.browser = nil
    try await waitFor { window.attachedSheet == nil }
    space.toggleGit()
    try await waitFor { !git.focused && git.displayedDiff == nil }
}

@MainActor
private func exerciseMultipleRepositories(_ model: Workspace, at root: URL, window: NSWindow,
                                          capture: (String) throws -> Void) async throws {
    let repos = try await makeNoteKit(root)
    model.add(root)
    let space = model.selected, git = space.git
    fillDrafts(space, repos)
    func waitFor(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !ready() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(30)) }
        try #require(ready(), "Git window did not settle")
    }
    try await waitFor { git.repositories.count == 3 && git.repositories.allSatisfy { $0.worktree != nil } }
    space.toggleGit()
    try await waitFor { git.focused && !space.terminalFocused }
    let app = try #require(git.repositories.first { $0.root.lastPathComponent == "app" })
    let api = try #require(git.repositories.first { $0.root.lastPathComponent == "api" })
    let docs = try #require(git.repositories.first { $0.root.lastPathComponent == "docs" })
    let originalTab = try #require(space.tab)
    let term = try #require(space.currentPane?.terminal)
    let pid = term.process.shellPid
    term.send(txt: "cd app\r")
    try await waitFor { space.currentPane?.currentDirectory?.path == app.id }
    #expect(git.focusRepository(at: space.currentPane?.currentDirectory))
    #expect(git.view.scope == app.id && git.selectedRepos.isEmpty)
    term.send(txt: "printf NEXTLINE_UNSENT")
    space.newTab(directory: api.root)
    let apiTab = try #require(space.tab)
    try await waitFor { space.currentPane?.currentDirectory?.path == api.id }
    let apiPane = try #require(space.currentPane)
    #expect(space.usesDirectory(api.root))
    apiPane.terminal.send(txt: "pwd\r")
    try await waitFor { String(decoding: apiPane.terminal.getBufferAsData(), as: UTF8.self).contains("NoteKit/api") }
    #expect(git.activeRepo?.id == app.id && git.selectedRepos.isEmpty)
    space.showTab(originalTab.id)
    try await waitFor { space.currentPane?.terminal === term && space.terminalFocused }
    git.openBatch(.commit)
    try await waitFor { git.batch?.phase == .review && window.attachedSheet != nil }
    let originalPreview = try #require(git.batch)
    space.showTab(apiTab.id)
    #expect(!git.focusRepository(at: space.currentPane?.currentDirectory))
    #expect(git.batch === originalPreview && git.targets.map(\.id) == [app.id])
    #expect(originalPreview.rows.map(\.id) == [app.id])
    git.batch = nil
    try await waitFor { window.attachedSheet == nil }
    apiPane.terminal.send(txt: "exit\r")
    try await waitFor { apiPane.exited }
    space.closePane(tabID: apiTab.id)
    try await waitFor { space.currentPane?.terminal === term && space.terminalFocused }
    #expect(term.process.shellPid == pid)
    #expect(space.currentPane?.currentDirectory?.path == app.id)
    #expect(String(decoding: term.getBufferAsData(), as: UTF8.self).contains("NEXTLINE_UNSENT"))
    #expect(!git.focusRepository(at: nil) && git.selectedRepos.isEmpty)
    git.clearFilters()
    git.selectedRepos = [app.id, api.id]
    git.choose(docs)
    #expect(git.targets.map(\.id).sorted() == [app.id, api.id].sorted())
    git.show(app, try #require(app.stagedChanges.first), staged: true)
    try await waitFor { git.displayedDiff != nil }
    try capture("multi-git")
    model.floatGit(true)
    let panel = try #require(model.gitWindow)
    try await waitFor { panel.isVisible && git.focused && git.displayedDiff != nil }
    #expect(git.selectedRepos == [app.id, api.id] && git.currentPath == "Export.swift")
    try await Task.sleep(for: .milliseconds(300))
    try capture("git-floating")
    git.managing = true
    try await waitFor { panel.attachedSheet != nil }
    try await Task.sleep(for: .milliseconds(230))
    try capture("git-repositories")
    git.managing = false
    try await waitFor { panel.attachedSheet == nil }
    git.view.filter = .outgoing
    git.view.query = "exporttests"
    #expect(git.step(1, in: space.project))
    try await waitFor { git.displayedDiff != nil }
    #expect(git.currentPath == "ExportTests.swift" && git.activeRepo?.id == api.id)
    try await Task.sleep(for: .milliseconds(160))
    try capture("git-filter")
    git.clearFilters()
    git.show(app, try #require(app.stagedChanges.first), staged: true)
    try await waitFor { git.displayedDiff != nil }
    let close = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command],
        timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "w",
        charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13))
    try #require(panel.performKeyEquivalent(with: close))
    try await waitFor { !panel.isVisible && space.terminalFocused && !space.project.gitVisible }
    #expect(term.process.shellPid == pid && term.process.running)
    space.toggleGit()
    try await waitFor { panel.isVisible && git.focused && git.displayedDiff != nil }
    let commitKey = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command],
        timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "k",
        charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40))
    try #require(panel.performKeyEquivalent(with: commitKey))
    try await waitFor { git.batch?.phase == .review && panel.attachedSheet != nil }
    #expect(git.batch?.rows.count == 2 && window.attachedSheet == nil)
    let other = try #require(model.spaces.first { !$0.project.isHome && $0 !== space })
    model.select(other)
    try await waitFor { panel.attachedSheet == nil && panel.title.contains(other.project.name) }
    #expect(git.batch == nil && other.git.batch == nil && other.project.gitDrafts[app.draftKey] == nil)
    model.select(space)
    try await waitFor { panel.isVisible && !git.scanning && git.displayedDiff != nil }
    #expect(git.selectedRepos.isEmpty && git.activeRepo?.id == app.id && git.currentPath == "Export.swift")
    #expect(space.project.gitDrafts[app.draftKey] == "增加批量导出入口")
    git.selectedRepos = [app.id, api.id]
    git.openBatch(.fetch)
    try await settleBatch(git)
    let background = try #require(git.batch)
    background.execute(in: space)
    model.select(other)
    try await settleBatch(git)
    #expect(background.completed.count == 2 && git.lastBatch === background)
    #expect(other.git.lastBatch !== background && other.project.lastFetch(app) == nil)
    model.select(space)
    try await waitFor { panel.isVisible && !git.scanning && git.displayedDiff != nil }
    #expect(space.project.lastFetch(app)?.success != nil && space.project.gitDrafts[app.draftKey] == "增加批量导出入口")
    #expect(term.process.shellPid == pid && term.process.running)
    #expect(String(decoding: term.getBufferAsData(), as: UTF8.self).contains("printf NEXTLINE_UNSENT"))
    term.send(txt: "\u{15}")
    git.selectedRepos = [app.id, api.id]
    model.floatGit(false)
    try await waitFor { !panel.isVisible && git.focused && !space.terminalFocused && git.displayedDiff != nil }
    #expect(space.project.gitVisible && git.currentPath == "Export.swift")
    let frame = window.frame
    model.inspectorHidden = true
    git.marked.insert("Export.swift")
    window.setContentSize(NSSize(width: 820, height: 490))
    try await Task.sleep(for: .milliseconds(150))
    try capture("multi-compact")
    window.setFrame(frame, display: true)
    model.inspectorHidden = false
    git.marked.removeAll()
    try await waitFor { git.focused && !space.terminalFocused }
    let shortcut = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift, .command],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "K",
        charactersIgnoringModifiers: "K", isARepeat: false, keyCode: 40))
    try #require(window.performKeyEquivalent(with: shortcut))
    try await settleBatch(git)
    try await waitFor { window.attachedSheet != nil }
    let first = try #require(git.batch)
    #expect(first.kind == .push && first.rows.count == 2)
    #expect(!first.canExecute(space.project))
    git.batch = nil
    try await waitFor { window.attachedSheet == nil }
    git.openBatch(.commit)
    try await settleBatch(git)
    let commit = try #require(git.batch)
    try #require(commit.canExecute(space.project))
    try await Task.sleep(for: .milliseconds(300))
    try capture("multi-commit")
    commit.execute(in: space, thenPush: true)
    try await settleBatch(git)
    try #require(commit.completed.count == 2)
    #expect(try await remoteHead(app) != Git.status(app.root).head)
    try capture("multi-local-results")
    commit.previewPush(git)
    try await settleBatch(git)
    let push = try #require(git.batch)
    try #require(push.canExecute(space.project))
    try await Task.sleep(for: .milliseconds(300))
    try #require(window.attachedSheet != nil)
    try capture("multi-push")
    model.theme = .dark
    try await Task.sleep(for: .milliseconds(200))
    try capture("multi-push-dark")
    try hook("exit 1", at: api.root, name: "pre-push")
    push.execute(in: space)
    try await settleBatch(git)
    #expect(push.completed.map(\.id) == [app.id])
    #expect(push.retryable.map(\.id) == [api.id])
    try capture("multi-partial")
    try hook("exit 0", at: api.root, name: "pre-push")
    push.retry(git)
    try await settleBatch(git)
    let retry = try #require(git.batch)
    try #require(retry.rows.map(\.id) == [api.id] && retry.canExecute(space.project))
    try await Task.sleep(for: .milliseconds(250))
    try capture("multi-retry")
    retry.execute(in: space)
    try await settleBatch(git)
    try await waitFor { window.attachedSheet == nil }
    #expect(try await remoteHead(api) == Git.status(api.root).head)
    #expect(space.project.gitDrafts[docs.draftKey] == "整理旧版文档")
    #expect(await Git.status(docs.root).head == docs.head)
    model.theme = .light
    let selected = git.selectedRepos
    let appBefore = await Git.status(app.root)
    git.openBatch(.fetch, rows: git.repositories.map { GitBatch.Row($0) })
    try await settleBatch(git)
    let fetch = try #require(git.batch)
    try #require(fetch.canExecute(space.project))
    try await waitFor { window.attachedSheet != nil }
    try await Task.sleep(for: .milliseconds(300))
    try capture("git-fetch")
    fetch.execute(in: space)
    try await settleBatch(git)
    #expect(fetch.completed.count == 3)
    try await Task.sleep(for: .milliseconds(240))
    try capture("git-fetch-results")
    git.batch = nil
    try await waitFor { window.attachedSheet == nil }
    let apiURL = api.root.appendingPathComponent("ExportAPI.swift")
    let contents = """
    struct ExportOptions {
        var includeImages = false
        var preserveLinks = true
        var folder = "Notes"
        var format = "Markdown"
    }
    """ + "\n"
    _ = try await Git.run(api.root, ["branch", "release/v1"])
    _ = try await Git.run(api.root, ["switch", "-c", "feature/markdown"])
    try contents.write(to: apiURL, atomically: true, encoding: .utf8)
    _ = try await Git.run(api.root, ["commit", "-am", "支持 Markdown 导出选项"])
    _ = try await Git.run(api.root, ["switch", api.branch])
    _ = try await Git.run(api.root, ["commit", "--allow-empty", "-m", "更新导出接口说明"])
    _ = try await Git.run(api.root, ["merge", "--no-ff", "-m", "合并 Markdown 导出支持", "feature/markdown"])
    _ = try await Git.run(api.root, ["tag", "v1.1"])
    let target = await Git.status(api.root)
    git.update(target)
    git.openBrowser(.branches, repo: target)
    let browser = try #require(git.browser)
    try await waitFor { window.attachedSheet != nil }
    try await Task.sleep(for: .milliseconds(450))
    try capture("git-branches")
    browser.tab = .worktrees
    let linked = root.appendingPathComponent("接口预览")
    let choices = try await Git.branches(target)
    let release = try #require(choices.first { $0.name == "release/v1" })
    browser.perform(git, repo: target, note: "已创建工作树") {
        _ = try await Git.addWorktree(target, to: linked, branch: release.name, existing: release)
    }
    try await settleBatch(git)
    try #require(git.problem == nil)
    let rows = try await Git.worktrees(target)
    let preview = try #require(rows.first { $0.id == linked.path })
    #expect(!space.usesDirectory(linked) && !space.usesDirectory(api.root) && space.usesDirectory(app.root))
    try await Task.sleep(for: .milliseconds(400))
    try capture("git-worktrees")
    browser.perform(git, repo: target, note: "已移除工作树") {
        try await Git.removeWorktree(target, row: preview)
        git.forgetWorktree(preview.id)
    }
    try await settleBatch(git)
    #expect(git.problem == nil && !FileManager.default.fileExists(atPath: linked.path))
    browser.showHistory("")
    try await waitFor { !browser.loading && browser.commits.count >= 9 }
    #expect(Set(browser.commits.map(\.repo.id)) == [api.id, app.id, docs.id])
    try await Task.sleep(for: .milliseconds(200))
    try capture("git-all-history")
    browser.showHistory(api.id)
    try await waitFor { !browser.loading && browser.commits.count == 6 }
    try await Task.sleep(for: .milliseconds(300))
    try capture("git-history")
    func findHistory(_ view: NSView) -> NSTableView? {
        if let table = view as? NSTableView, table.numberOfRows == browser.commits.count { return table }
        return view.subviews.lazy.compactMap(findHistory).first
    }
    let sheet = try #require(window.attachedSheet)
    let content = try #require(sheet.contentView)
    let table = try #require(findHistory(content))
    try #require(sheet.makeFirstResponder(table))
    let down = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad],
        timestamp: 0, windowNumber: sheet.windowNumber, context: nil, characters: "\u{F701}",
        charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: 125))
    let nextID = try #require(browser.commits.dropFirst().first?.id)
    table.keyDown(with: down)
    try await waitFor { browser.selectedID == nextID }
    #expect(git.activeRepo?.id == api.id && git.batch == nil)
    browser.base = browser.commits.first { $0.oid == target.head }
    browser.selectedID = browser.commits.last?.id
    try await Task.sleep(for: .milliseconds(200))
    try capture("git-compare")
    browser.showHistory(app.id)
    try await waitFor { !browser.loading && browser.commits.count == 2 }
    #expect(git.activeRepo?.id == api.id)
    browser.switchTo(.create("fix/export-path", from: nil), repo: target, git: git)
    try await settleBatch(git)
    let created = try #require(git.activeRepo)
    try #require(created.branch == "fix/export-path")
    try contents.replacingOccurrences(of: "Notes", with: "Archive")
        .write(to: apiURL, atomically: true, encoding: .utf8)
    let modified = await Git.status(api.root)
    git.update(modified)
    browser.tab = .stash
    browser.perform(git, repo: modified, note: "已搁置 1 项改动") {
        try await Git.stash(modified, message: "保留自定义导出目录", includeUntracked: false)
    }
    try await settleBatch(git)
    try #require(git.problem == nil)
    try await Task.sleep(for: .milliseconds(350))
    try capture("git-stash")
    model.theme = .dark
    try await Task.sleep(for: .milliseconds(250))
    try capture("git-stash-dark")
    browser.tab = .history
    try await waitFor { !browser.loading && browser.commits.first?.repo.id == app.id }
    try await Task.sleep(for: .milliseconds(400))
    try capture("git-history-dark")
    git.browser = nil
    try await waitFor { window.attachedSheet == nil }
    window.setContentSize(NSSize(width: 820, height: 490))
    try await Task.sleep(for: .milliseconds(150))
    git.openBrowser(.history)
    let small = try #require(git.browser)
    small.showHistory(api.id)
    try await waitFor { !small.loading && !small.commits.isEmpty && window.attachedSheet != nil }
    try await Task.sleep(for: .milliseconds(350))
    try capture("git-history-compact")
    git.browser = nil
    try await waitFor { window.attachedSheet == nil }
    window.setFrame(frame, display: true)
    model.theme = .light
    #expect(git.selectedRepos == selected)
    model.newRecord(.todo)
    let task = try #require(space.editor)
    task.binding(\.title).wrappedValue = "验证导出的客户端和接口"
    let branch = TaskGitLink(appBefore, reference: "refs/heads/" + appBefore.branch)
    let commitLink = TaskGitLink(created, reference: created.head)
    task.toggleLink(branch)
    task.toggleLink(commitLink)
    task.linkingGit = true
    try await waitFor { window.attachedSheet != nil }
    try await Task.sleep(for: .milliseconds(420))
    try capture("task-git")
    task.linkingGit = false
    try await waitFor { window.attachedSheet == nil }
    try #require(space.closeEditor(complete: true))
    #expect(try space.store.entries(in: space.id).first { $0.id == task.entry.id }?.gitLinks == [branch, commitLink])
    await space.viewLink(commitLink)
    try await waitFor { window.attachedSheet != nil && git.browser?.commits.first?.oid == created.head }
    #expect(git.browser?.filter.hash == created.head && git.browser?.historyID == api.id)
    git.browser = nil
    try await waitFor { window.attachedSheet == nil }
    await space.viewLink(branch)
    try await waitFor { window.attachedSheet != nil && git.browser?.commits.first?.oid == appBefore.head }
    #expect(git.browser?.filter.branch == branch.reference && git.browser?.historyID == app.id)
    git.browser = nil
    try await waitFor { window.attachedSheet == nil }
    #expect(git.selectedRepos == selected)
    #expect(await Git.status(app.root) == appBefore)
    #expect(space.project.gitDrafts[docs.draftKey] == "整理旧版文档")
    space.toggleGit()
}

@MainActor
private func exerciseSync(_ model: Workspace, at root: URL, window: NSWindow, capture: (String) throws -> Void) async throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try await initializeGitFixture(root)
    let before = try await makeIncoming(root)
    model.add(root)
    let space = model.selected, git = space.git
    func waitFor(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(7)
        while !ready() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(30)) }
        try #require(ready(), "Sync did not settle · \(git.problem ?? git.browser?.sync.problem ?? "")")
    }
    try await waitFor { git.activeRepo?.worktree != nil }
    space.toggleGit()
    try await waitFor { git.focused }
    let repo = try #require(git.activeRepo)
    git.openBrowser(.sync)
    let browser = try #require(git.browser)
    let sync = browser.sync
    try await waitFor { sync.upstream != nil && window.attachedSheet != nil }
    sync.fetchForPull(repo, browser: browser, space: space)
    try await settleBatch(git)
    let review = try #require(sync.review)
    #expect(review.diverged && git.activeRepo?.head == before.head)
    try await Task.sleep(for: .milliseconds(400))
    try capture("git-pull")
    sync.integrate(review, allowDivergence: true, browser: browser, git: git)
    try await settleBatch(git)
    try await waitFor { sync.session?.conflicts.count == 1 }
    let session = try #require(sync.session)
    #expect(!session.canContinue)
    try await Task.sleep(for: .milliseconds(310))
    try capture("git-merge")
    let message = "保留文档目录并更新导出宽度"
    sync.message = message
    await sync.openConflict(try #require(session.conflicts.first), in: session, browser: browser, git: git)
    let conflict = try #require(sync.editing)
    try await waitFor { window.attachedSheet?.attachedSheet != nil }
    try await Task.sleep(for: .milliseconds(320))
    func findEditor(_ view: NSView) -> NSTextView? {
        if let text = view as? NSTextView, text.string == conflict.initial { return text }
        return view.subviews.lazy.compactMap(findEditor).first
    }
    let content = try #require(window.attachedSheet?.attachedSheet?.contentView)
    let editor = try #require(findEditor(content))
    let marker = (editor.string as NSString).range(of: "<<<<<<<")
    try #require(marker.location != NSNotFound)
    #expect(editor.layoutManager?.temporaryAttribute(.backgroundColor, atCharacterIndex: marker.location, effectiveRange: nil) != nil)
    #expect(!editor.isAutomaticQuoteSubstitutionEnabled && !editor.isAutomaticDashSubstitutionEnabled)
    try capture("git-conflict")
    model.theme = .dark
    try await Task.sleep(for: .milliseconds(240))
    try capture("git-conflict-dark")
    let result = conflict.local.replacingOccurrences(of: "960", with: "1280")
    for offset in 0...1 {
        let text = editor.string
        let block = try #require(ConflictBlock.scan(text, width: conflict.width).blocks.first)
        editor.insertText(offset == 0 ? block.local : block.incoming, replacementRange: NSRange(block.range, in: text))
        try await Task.sleep(for: .milliseconds(100))
    }
    #expect(editor.string == result)
    try capture("git-conflict-reviewed")
    sync.resolve(conflict, result: editor.string, browser: browser, git: git)
    try await settleBatch(git)
    try await waitFor { sync.session?.canContinue == true && window.attachedSheet?.attachedSheet == nil }
    let resolved = try #require(sync.session)
    #expect(sync.message == message)
    try await Task.sleep(for: .milliseconds(300))
    try capture("git-resolved")
    sync.finish(resolved, browser: browser, git: git)
    try await settleBatch(git)
    try await waitFor { git.activeRepo?.merging == false && git.activeRepo?.head != before.head }
    #expect(try await Git.text(root, ["show", "HEAD:Export.swift"]) == result)
    #expect(try await Git.text(root, ["log", "-1", "--format=%s"]).trimmed == message)
    git.browser = nil
    try await waitFor { window.attachedSheet == nil }
    space.toggleGit()
    model.theme = .light
}
