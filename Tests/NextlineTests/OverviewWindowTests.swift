import SwiftUI
import Testing
@testable import Nextline

@MainActor
func exerciseOverview(_ model: Workspace, window: WorkspaceWindow, project: URL, capture: (String) throws -> Void) async throws {
    let first = model.selected
    model.theme = .light
    first.switchPage(.ideas)
    first.project.gitVisible = true
    window.setContentSize(NSSize(width: 1512, height: 949))
    try await Task.sleep(for: .milliseconds(450))
    try capture("ui-home")
    window.setContentSize(NSSize(width: 820, height: 490))
    try await Task.sleep(for: .milliseconds(400))
    try capture("ui-small")
    window.setContentSize(NSSize(width: 1300, height: 760))
    model.showOverview(.today)
    let sheet = try await overviewSheet(window)
    try capture("ui-empty")
    try checkCenteredActions(in: sheet)
    let field = try #require(sheet.firstResponder as? NSTextView)
    let searchFrame = try searchBounds(field)
    field.insertText("找不到", replacementRange: NSRange(location: 0, length: 0))
    try await Task.sleep(for: .milliseconds(350))
    #expect(try searchBounds(field) == searchFrame)
    try capture("ui-none")
    try await click(sheet, 590, 76)
    try capture("ui-cleared")
    #expect(field.string.isEmpty)
    #expect(try searchBounds(field) == searchFrame)
    try await click(sheet, 315, 356)
    try await waitForCondition { window.attachedSheet == nil && first.editor != nil }
    let editor = try #require(first.editor)
    let title = try #require(window.firstResponder as? NSTextView)
    #expect(editor.isNewTask)
    #expect(editor.entry.planned(on: .now))
    title.insertText("检查导出目录", replacementRange: NSRange(location: 0, length: 0))
    try await waitForCondition { editor.entry.title == "检查导出目录" && !editor.dirty }
    try await Task.sleep(for: .milliseconds(420))
    try capture("ui-add")
    try await click(window, 1245, 70)
    let today = try await overviewSheet(window)
    let after = try #require(today.firstResponder as? NSTextView)
    #expect(try searchBounds(after) == searchFrame)
    try capture("ui-results")
    try await click(today, 39, 179)
    try capture("ui-done")
    #expect(first.entries.first?.state == .done)
    try await click(today, 39, 179)
    try capture("ui-reopened")
    #expect(first.entries.first?.state == .todo)
    try await click(today, 560, 178)
    try capture("ui-pick")
    #expect(first.entries.first?.plannedDay == nil)
    try await click(today, 390, 356)
    try capture("ui-choose")
    try await click(today, 560, 178)
    try capture("ui-added")
    #expect(try first.store.entries(in: first.id).first?.planned(on: .now) == true)
    model.overview = nil
    try await waitForCondition { window.attachedSheet == nil }
    first.begin(.todo)
    let second = try #require(first.editor)
    second.binding(\.title).wrappedValue = "增加导出按钮"
    second.organize(priority: .high, tags: ["设计", "交互"], today: true)
    try #require(first.closeEditor(complete: true))
    model.theme = .dark
    model.showOverview(.today)
    let keyboard = try await overviewSheet(window)
    let search = try #require(keyboard.firstResponder as? NSTextView)
    search.insertText("导出", replacementRange: NSRange(location: 0, length: 0))
    try await Task.sleep(for: .milliseconds(250))
    try capture("ui-key-first")
    let down = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: keyboard.windowNumber, context: nil,
        characters: "\u{f701}", charactersIgnoringModifiers: "\u{f701}", isARepeat: false, keyCode: 125))
    keyboard.sendEvent(down)
    try await Task.sleep(for: .milliseconds(250))
    try capture("ui-key-second")
    search.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    try await waitForCondition { window.attachedSheet == nil && first.editor != nil }
    #expect(first.editor?.entry.id == editor.entry.id)
    let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
        characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
    window.sendEvent(escape)
    let returned = try await overviewSheet(window)
    #expect((returned.firstResponder as? NSTextView)?.string == "导出")
    try capture("ui-return")
    model.overview = nil
    try await waitForCondition { window.attachedSheet == nil }
    try await initializeGitFixture(project)
    _ = try await Git.run(project, ["commit", "--allow-empty", "-m", "初始化项目"])
    model.add(project)
    let other = model.selected
    try #require(other !== first)
    other.switchPage(.ideas)
    other.toggleGit()
    try await waitForCondition { other.git.activeRepo?.dirty == false }
    let pane = try #require(other.currentPane)
    pane.terminal.suspendsRenderingWhenNotVisible = false
    defer { pane.terminal.suspendsRenderingWhenNotVisible = true }
    let renders = pane.terminal.diagnostics.renders
    model.theme = .light
    try await waitForCondition {
        pane.terminal.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .aqua &&
            pane.terminal.diagnostics.renders > renders
    }
    #expect(pane.terminal.layer?.backgroundColor == pane.layer?.backgroundColor)
    let background = try #require(pane.terminal.layer?.backgroundColor)
    let rgb = try #require(NSColor(cgColor: background)?.usingColorSpace(.sRGB))
    #expect(rgb.brightnessComponent > 0.9)
    try await Task.sleep(for: .milliseconds(350))
    try capture("ui-clean")
    other.git.view.query = "不存在的文件"
    try await Task.sleep(for: .milliseconds(250))
    try capture("ui-git-none")
    other.git.clearFilters()
    window.setContentSize(NSSize(width: 820, height: 490))
    try await Task.sleep(for: .milliseconds(350))
    try capture("ui-small-clean")
    let width = UserDefaults.standard.object(forKey: "rightWidth")
    defer { UserDefaults.standard.set(width, forKey: "rightWidth") }
    UserDefaults.standard.set(288, forKey: "rightWidth")
    other.project.name = "用于验证项目名称特别长时各项操作仍然可用的大型移动应用与桌面客户端集成项目"
    other.switchPage(.tasks)
    other.notebook.priority = .high
    try await Task.sleep(for: .milliseconds(300))
    try capture("ui-narrow-filter")
    other.begin(.todo)
    let draft = try #require(other.editor)
    draft.binding(\.title).wrappedValue = "准备发布前核对全部优先级、筛选与项目名称的显示"
    draft.organize(priority: .high, tags: ["交互", "1234567890特别长的标签"], today: true)
    draft.binding(\.acceptance).wrappedValue = [.init(text: "在最小窗口下检查按钮和验收条件")]
    try await Task.sleep(for: .milliseconds(450))
    try capture("ui-narrow-editor")
    try #require(other.closeEditor())
    other.begin(.draft)
    try await Task.sleep(for: .milliseconds(300))
    try capture("ui-narrow-idea")
    try #require(other.closeEditor())
    model.theme = .dark
    model.showOverview(.search)
    let all = try await overviewSheet(window)
    let query = try #require(all.firstResponder as? NSTextView)
    query.insertText("不存在", replacementRange: NSRange(location: 0, length: 0))
    try await Task.sleep(for: .milliseconds(250))
    try capture("ui-dark-none")
    query.insertText("增加导出", replacementRange: NSRange(location: 0, length: query.string.utf16.count))
    query.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    try await waitForCondition { window.attachedSheet == nil && model.selected === first && first.editor != nil }
    #expect(first.editor?.entry.id == second.entry.id)
    first.editor?.linkingGit = true
    try await waitForCondition { window.attachedSheet != nil }
    try await Task.sleep(for: .milliseconds(350))
    try capture("ui-no-repository")
    first.editor?.linkingGit = false
    try await waitForCondition { window.attachedSheet == nil }
    try #require(first.closeEditor())
    let back = try await overviewSheet(window)
    #expect((back.firstResponder as? NSTextView)?.string == "增加导出")
    model.overview = nil
    try await waitForCondition { window.attachedSheet == nil }
    let group = Entry(project: first.id, state: .group, title: "批量导出计划")
    try first.store.save([group])
    first.accept(group)
    model.showOverview(.search)
    let groups = try await overviewSheet(window)
    let term = try #require(groups.firstResponder as? NSTextView)
    term.insertText("批量导出", replacementRange: NSRange(location: 0, length: 0))
    term.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    try await waitForCondition { first.groupPreview?.id == group.id && window.attachedSheet != nil }
    try await Task.sleep(for: .milliseconds(300))
    try capture("ui-group")
    first.groupPreview = nil
    try await waitForCondition { (window.attachedSheet?.firstResponder as? NSTextView)?.string == "批量导出" }
    #expect(model.overview?.selection == group.id)
    model.overview = nil
    try await waitForCondition { window.attachedSheet == nil }
}

@MainActor
func searchBounds(_ editor: NSTextView) throws -> NSRect {
    let control = try #require(editor.delegate as? NSTextField)
    control.window?.contentView?.layoutSubtreeIfNeeded()
    #expect(control.currentEditor() === editor)
    let frame = control.convert(control.bounds, to: nil)
    #expect(editor.convert(editor.bounds, to: nil).midY == frame.midY)
    return frame
}

@MainActor
private func checkCenteredActions(in sheet: NSWindow) throws {
    let view = try #require(sheet.contentView)
    let pixels = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: pixels)
    let scale = CGFloat(pixels.pixelsWide) / view.bounds.width
    // Check the symbol and the filled action independently, in points on either display scale.
    for band in [210..<270, 335..<380] {
        var xs = IndexSet()
        for y in band {
            for x in 0..<Int(view.bounds.width) {
                guard let color = pixels.colorAt(x: Int(CGFloat(x) * scale), y: Int(CGFloat(y) * scale))?.usingColorSpace(.sRGB),
                      color.alphaComponent > 0.5, color.greenComponent - color.redComponent > 0.25 else { continue }
                xs.insert(x)
            }
        }
        let midpoint = try CGFloat(#require(xs.first) + #require(xs.last)) / 2
        #expect(abs(midpoint - view.bounds.midX) < 2)
    }
}

@MainActor
private func overviewSheet(_ window: NSWindow) async throws -> NSWindow {
    try await waitForCondition { (window.attachedSheet?.firstResponder as? NSTextView)?.isFieldEditor == true }
    try await Task.sleep(for: .milliseconds(350))
    return try #require(window.attachedSheet)
}

@MainActor
func click(_ window: NSWindow, _ x: CGFloat, _ y: CGFloat) async throws {
    let point = NSPoint(x: x, y: window.frame.height - y)
    func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }
    let down = try mouse(.leftMouseDown)
    let up = try mouse(.leftMouseUp)
    window.sendEvent(down)
    window.sendEvent(up)
    try await Task.sleep(for: .milliseconds(300))
}
