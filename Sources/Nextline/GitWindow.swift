import SwiftUI

@MainActor
final class GitWindow: NSWindow, NSWindowDelegate {
    private weak var space: Space?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1050, height: 630),
                   styleMask: [.titled, .resizable, .closable, .miniaturizable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        delegate = self
        minSize = NSSize(width: 800, height: 490)
        collectionBehavior.insert(.fullScreenAuxiliary)
        center()
        setFrameAutosaveName("Nextline.Git")
    }

    func show(_ space: Space, focus: Bool) {
        if self.space !== space {
            self.space = space
            let hosting = NSHostingView(rootView: GitTool(space: space, floating: true).tint(Color.sea))
            hosting.sizingOptions = []
            contentView = hosting
        }
        title = "Git · \(space.project.name)"
        if focus {
            makeKeyAndOrderFront(nil)
            space.git.focusRequested = true
        } else { orderFront(nil) }
    }

    func hide() {
        orderOut(nil)
        contentView = nil
        space = nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if attachedSheet == nil { space?.toggleGit() }
        return false
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let space, attachedSheet == nil else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        if flags == .command && (event.keyCode == 13 || event.keyCode == 25) {
            space.toggleGit()
            return true
        }
        if event.keyCode == 40, flags == .command || flags == [.command, .shift],
           !(firstResponder is NSTextView), !space.git.targets.isEmpty {
            space.git.openBatch(flags.contains(.shift) ? .push : .commit)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53, attachedSheet == nil, !(firstResponder is NSTextView),
           let space {
            if space.git.enlarged { space.git.enlarged = false } else { space.toggleGit() }
            return
        }
        super.sendEvent(event)
    }
}

extension Workspace {
    func showGitWindow(focus: Bool) {
        guard selected.project.gitVisible, gitFloating else { return }
        if gitWindow == nil { gitWindow = GitWindow() }
        gitWindow?.show(selected, focus: focus)
    }

    func floatGit(_ floating: Bool) {
        guard gitFloating != floating, selected.git.batch == nil, selected.git.browser == nil else { return }
        gitFloating = floating
        selected.git.enlarged = selected.needsEditorHeight()
        UserDefaults.standard.set(floating, forKey: "gitFloating")
        selected.git.focusRequested = true
        if floating {
            showGitWindow(focus: true)
        } else {
            gitWindow?.hide()
            window?.makeKeyAndOrderFront(nil)
        }
    }

    func toggleGitShortcut() {
        focusMode = false
        let git = selected.git
        if !selected.gitShowing() || (gitFloating ? gitWindow?.isKeyWindow == true : git.focused) {
            selected.toggleGit()
        } else if gitFloating {
            showGitWindow(focus: true)
        } else {
            git.previousFocus = window?.firstResponder as? NSView
            git.focusRequested = true
        }
    }
}

extension Space {
    var gitWindow: NSWindow? { workspace?.gitFloating == true ? workspace?.gitWindow : deck.window }
    var gitCoversTerminal: Bool { git.enlarged && workspace?.gitFloating != true }

    var editingInspector: Bool {
        workspace?.inspectorHidden != true && (editor != nil || importing != nil || reviewing != nil)
    }

    // Preserve the project's docking preference while the editor needs the whole height.
    func needsEditorHeight(_ height: CGFloat? = nil) -> Bool {
        guard editingInspector, workspace?.gitFloating != true,
              git.batch == nil, git.browser == nil, !git.managing else { return false }
        return canvasOpen || (height ?? workspace?.window?.contentView?.bounds.height ?? .infinity) < 665
    }

    func gitShowing(_ height: CGFloat? = nil) -> Bool {
        project.gitVisible && (git.enlarged || !needsEditorHeight(height))
    }

    func toggleGit() {
        project.gitVisible = !gitShowing()
        if project.gitVisible {
            git.enlarged = needsEditorHeight()
            git.previousFocus = deck.window?.firstResponder as? NSView
            git.focusRequested = true
            workspace?.showGitWindow(focus: true)
        } else {
            // A quick reopen can keep the same GitTool alive. Release its preview on disappearance.
            git.enlarged = false
            git.focusRequested = false
            if workspace?.gitFloating == true {
                workspace?.gitWindow?.hide()
                workspace?.window?.makeKeyAndOrderFront(nil)
            }
            if let previous = git.previousFocus, let window = deck.window, previous.window === window,
               !previous.isHiddenOrHasHiddenAncestor {
                window.makeFirstResponder(previous)
            } else { focusTerminal() }
            git.previousFocus = nil
        }
    }
}
