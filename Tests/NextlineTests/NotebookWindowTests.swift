import AppKit
import Testing
@testable import Nextline

@MainActor
func exerciseNotebook(_ model: Workspace, window: WorkspaceWindow, capture: (String) throws -> Void) async throws {
    func key(_ code: UInt16, _ characters: String, flags: NSEvent.ModifierFlags = []) throws {
        window.sendEvent(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
    }
    let space = model.selected
    let terminal = try #require(space.currentPane?.terminal)
    terminal.suspendsRenderingWhenNotVisible = false
    let pid = terminal.process.shellPid
    model.theme = .light
    window.setContentSize(NSSize(width: 1040, height: 640))
    space.switchPage(.tasks)
    var first = Entry(project: space.id, state: .doing, title: "整理交付文档", body: "核对发布清单")
    first.tags = ["文档"]
    var second = Entry(project: space.id, state: .todo, title: "检查导出内容", body: "生成归档文件")
    second.acceptance = [.init(text: "检查发布清单中的文件名")]
    try space.store.save([second, first])
    space.accept(second)
    space.accept(first)
    space.notebook.collapsed = [.todo]
    try await Task.sleep(for: .milliseconds(250))
    model.showInspector()
    try await waitForCondition { (window.firstResponder as? NSTextView)?.isFieldEditor == true }
    let field = try #require(window.firstResponder as? NSTextView)
    let searchFrame = try searchBounds(field)
    field.insertText("发布清单", replacementRange: NSRange(location: 0, length: 0))
    try await waitForCondition { space.notebook.query == "发布清单" }
    try await Task.sleep(for: .milliseconds(200))
    #expect(try searchBounds(field) == searchFrame)
    try capture("notebook-search")
    try key(125, "\u{f701}", flags: [.numericPad, .function])
    try await Task.sleep(for: .milliseconds(150))
    try capture("notebook-select")
    #expect(space.notebook.selected == second.id)
    #expect(window.firstResponder === field)
    try key(36, "\r")
    try await waitForCondition { space.editor?.entry.id == second.id }
    try await waitForCondition { (window.firstResponder as? NSTextView)?.string == second.body }
    try capture("notebook-open")
    try key(53, "\u{1b}")
    try await waitForCondition { (window.firstResponder as? NSTextView)?.string == "发布清单" }
    #expect(space.notebook.selected == second.id)
    try key(53, "\u{1b}")
    try await waitForCondition { space.notebook.query.isEmpty }
    #expect(space.notebook.collapsed == [.todo])
    try capture("notebook-return")
    try key(53, "\u{1b}")
    try await waitForCondition { space.terminalFocused }
    window.setContentSize(NSSize(width: 820, height: 490))
    let list = space.notebook
    model.newRecord(.draft)
    let editor = try #require(space.editor)
    editor.binding(\.title).wrappedValue = "添加离线导出"
    editor.binding(\.body).wrappedValue = "导出前先生成一份可供检查的预览。"
    try await Task.sleep(for: .milliseconds(400))
    try capture("turn-draft")
    space.toggleCanvas()
    try await Task.sleep(for: .milliseconds(400))
    try capture("turn-canvas")
    editor.binding(\.body).wrappedValue += "\n保留原文件。"
    try await click(window, 770, 432)
    try await waitForCondition { space.editor == nil && space.page == .tasks }
    let converted = try #require(space.sections()[.todo]?.first)
    #expect(converted.source == editor.entry.id && converted.body == editor.entry.body)
    #expect(space.entries.filter { $0.source == editor.entry.id }.count == 1)
    try capture("turn-task")
    try await click(window, 754, 111)
    #expect(space.notebook == list)
    try capture("turn-return")

    model.theme = .dark
    let source = Entry(project: space.id, state: .idea, title: "补充导出检查", body: "核对导出结果与已有清单")
    try space.store.save([source])
    space.accept(source)
    space.edit(source)
    try await waitForCondition { (window.firstResponder as? NSTextView)?.string == source.body }
    #expect(terminal.layer?.backgroundColor == space.currentPane?.layer?.backgroundColor)
    let background = try #require(terminal.layer?.backgroundColor)
    let color = try #require(NSColor(cgColor: background)?.usingColorSpace(.sRGB))
    #expect(color.brightnessComponent < 0.25)
    try capture("turn-idea")
    let shortcut = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "I",
        charactersIgnoringModifiers: "i", isARepeat: false, keyCode: 34))
    try #require(window.performKeyEquivalent(with: shortcut))
    try await waitForCondition { space.importing?.source.id == source.id && (window.firstResponder as? NSTextView)?.string == "" }
    try capture("check-paste")
    let input = try #require(window.firstResponder as? NSTextView)
    input.insertText("- 检查导出内容\n- 确认文件名\n- [x] 验证预览", replacementRange: NSRange(location: 0, length: 0))
    try await waitForCondition { !space.importText.isEmpty }
    try #require(window.performKeyEquivalent(with: shortcut))
    try await waitForCondition { space.reviewing?.items.count == 3 }
    #expect(space.reviewing?.items.map(\.selected) == [false, true, false])
    try await Task.sleep(for: .milliseconds(250))
    try capture("check-review")
    #expect(terminal.layer?.backgroundColor == space.currentPane?.layer?.backgroundColor)
    let batch = try #require(space.reviewing)
    let previous = NSApp.windows.filter(\.isVisible)
    try await click(window, 548, 228)
    let comparison = try #require(NSApp.windows.first { $0.isVisible && !previous.contains($0) })
    #expect(space.reviewing?.id == batch.id && space.editor == nil)
    try await click(comparison, comparison.frame.width - 67, 39)
    try await waitForCondition { space.editor?.entry.id == second.id }
    try await waitForCondition { (window.firstResponder as? NSTextView)?.string == second.body }
    try capture("check-original")
    try key(53, "\u{1b}")
    try await waitForCondition { space.reviewing?.id == batch.id }
    #expect(space.reviewing?.items == batch.items)
    let confirm = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
        charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    try await Task.sleep(for: .milliseconds(250))
    try #require(window.performKeyEquivalent(with: confirm))
    try await waitForCondition { space.recentImport?.count == 1 && space.reviewing == nil }
    #expect(space.entries.filter { $0.source == source.id }.map(\.title) == ["确认文件名"])
    #expect(try space.store.batches(in: space.id).first?.result == space.recentImport)
    try await Task.sleep(for: .milliseconds(250))
    try capture("check-done")
    let ids = try #require(space.recentImport)
    space.showImported(ids)
    try await Task.sleep(for: .milliseconds(150))
    try capture("check-result")
    model.showInspector()
    try await waitForCondition { (window.firstResponder as? NSTextView)?.isFieldEditor == true }
    #expect(space.page == .ideas && space.notebookResult == nil)
    #expect(String(decoding: terminal.getBufferAsData(), as: UTF8.self).contains("发布清单") == false)
    window.setContentSize(NSSize(width: 708, height: 490))
    model.newRecord(.draft)
    space.editor?.binding(\.body).wrappedValue = "窄侧栏下的灵感"
    try #require(space.closeEditor(complete: true))
    let idea = try #require(space.sections()[.idea]?.first)
    space.edit(idea)
    try await waitForCondition { (window.firstResponder as? NSTextView)?.string == idea.body }
    try capture("turn-narrow")
    try #require(window.performKeyEquivalent(with: shortcut))
    try await waitForCondition { space.importing?.source.id == idea.id }
    try await Task.sleep(for: .milliseconds(150))
    try capture("check-narrow")
    try key(53, "\u{1b}")
    try await waitForCondition { space.editor?.entry == idea && (window.firstResponder as? NSTextView)?.string == idea.body }
    space.toggleCanvas()
    let reopened = try #require(space.editor)
    reopened.binding(\.body).wrappedValue += "\n检查最后一次输入"
    try #require(window.performKeyEquivalent(with: shortcut))
    try await waitForCondition { space.importing?.source.body == reopened.entry.body && !space.canvasOpen }
    try await waitForCondition { (window.firstResponder as? NSTextView)?.string == "" }
    try key(53, "\u{1b}")
    try await waitForCondition { space.editor === reopened && space.canvasOpen }
    #expect(try space.store.entries(in: space.id).contains(reopened.entry))
    #expect(terminal.process.shellPid == pid)
}
