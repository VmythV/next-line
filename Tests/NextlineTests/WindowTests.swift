import SwiftUI
import Testing
@testable import Nextline

@Test(.enabled(if: ProcessInfo.processInfo.environment["NEXTLINE_UI_TESTS"] == "1"))
@MainActor func windowAndSessions() async throws {
    _ = NSApplication.shared
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("Nextline-\(UUID().uuidString)")
    let home = base.appendingPathComponent("测试 项目")
    let other = base.appendingPathComponent("另一个项目")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    let original = ProcessInfo.processInfo.environment
    let savedAppearance = UserDefaults.standard.string(forKey: "appearance")
    let initialAppearance = NSApp.appearance
    for key in ["ZDOTDIR", "HOME"] { setenv(key, base.path, 1) }
    defer {
        NSApp.appearance = initialAppearance
        UserDefaults.standard.set(savedAppearance, forKey: "appearance")
        for key in ["ZDOTDIR", "HOME"] {
            if let value = original[key] { setenv(key, value, 1) } else { unsetenv(key) }
        }
        try? FileManager.default.removeItem(at: base)
    }
    let store = try Storage(directory: base)
    let model = try Workspace(store: store, home: home)
    let window = WorkspaceWindow(contentRect: NSRect(x: 60, y: 120, width: 1300, height: 760),
                                 styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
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
        model.spaces.forEach { $0.shutdown() }
        window.orderOut(nil)
    }
    func capture(_ filename: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["NEXTLINE_CAPTURES"] else { return }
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
    UserDefaults.standard.register(defaults: ["useMetal": original["NEXTLINE_METAL"] == "1"])
    if let seconds = Int(original["NEXTLINE_LOAD_SECONDS"] ?? ""), (8...3600).contains(seconds) {
        _ = try await Git.run(other, ["init", "-b", "main"])
        model.add(other)
        try await Task.sleep(for: .milliseconds(600))
        try await exerciseLoad(model.selected, seconds: seconds)
        return
    }
    try "PROMPT='%F{cyan}%1~%f %F{green}❯%f '\n".write(to: base.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
    model.theme = .dark
    first.activate()
    try await Task.sleep(for: .milliseconds(650))
    try capture("home")
    let pane = try #require(first.currentPane)
    #expect(pane.running)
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
        try await Task.sleep(for: .milliseconds(200))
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
    active.terminal.send(txt: "OK\r")
    try await Task.sleep(for: .milliseconds(170))
    #expect(String(decoding: active.terminal.getBufferAsData(), as: UTF8.self).contains("PENDING_OK"))
    #expect(first.entries.count == 1)
    #expect(first.entries.first?.state == .idea)
    try capture("back")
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
    first.openImport(source)
    first.importText = "- [ ] 选择目录\n- [ ] 保存\n- [x] 跳过"
    try await Task.sleep(for: .milliseconds(250))
    #expect(window.attachedSheet == nil)
    try capture("import")
    let batch = ImportBatch(snapshot: source, items: try ImportParser.parse(first.importText), existing: first.entries)
    try first.saveBatch(batch)
    first.importing = nil
    first.importText = ""
    first.reviewing = batch
    first.reviewing?.items[1].title = "写入 Markdown"
    first.reviewing?.items[0].selected = false
    try await Task.sleep(for: .milliseconds(250))
    try capture("review")
    #expect(window.attachedSheet == nil)
    model.add(other)
    #expect(model.spaces.count == 2)
    #expect(model.selected.batches.isEmpty)
    model.select(first)
    let pending = try #require(store.batches(in: first.id).first)
    #expect(pending.items.filter(\.selected).map(\.title) == ["写入 Markdown"])
    try first.importTasks(pending)
    #expect(first.taskCount == 1)
    #expect(first.entries.first { $0.state == .todo }?.source == source.id)
    #expect(first.entries.first { $0.id == source.id }?.state == .decomposed)
    #expect(active.terminal.process.running)
    try await Task.sleep(for: .milliseconds(200))
    try capture("imported")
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
    defer { fresh.shutdown() }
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
}
