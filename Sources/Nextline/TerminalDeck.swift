import SwiftUI
import SwiftTerm

@MainActor
private final class TileSplit: NSSplitView {
    var fraction: Double = 0.5
    var didAdjust: (() -> Void)?
    override var dividerColor: NSColor { .separatorColor }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        guard subviews.count == 2, bounds.width > dividerThickness, bounds.height > dividerThickness else { return }
        let dimension = (isVertical ? bounds.width : bounds.height) - dividerThickness
        let extent = min(dimension / 2, isVertical ? 135 : 70)
        let length = min(max(extent, (dimension * fraction).rounded()), dimension - extent)
        let split = bounds.divided(atDistance: max(0, length), from: isVertical ? .minXEdge : .minYEdge)
        subviews[0].frame = split.slice
        subviews[1].frame = split.remainder.divided(atDistance: dividerThickness, from: isVertical ? .minXEdge : .minYEdge).remainder
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            fraction = 0.5
        } else {
            super.mouseDown(with: event)
            guard let first = subviews.first else { return }
            let dimension = (isVertical ? bounds.width : bounds.height) - dividerThickness
            let length = isVertical ? first.frame.width : first.frame.height
            fraction = min(0.95, max(0.05, length / max(1, dimension)))
        }
        resizeSubviews(withOldSize: bounds.size)
        didAdjust?()
    }
}

@MainActor
final class TerminalDeck: NSView {
    weak var space: Space?
    private var tree: NSView?
    private var current: UUID?
    private var zoomed: UUID?

    override func layout() {
        super.layout()
        guard bounds.width > 1, bounds.height > 1 else { return }
        if tree == nil, let space, space.available, space.tab != nil { show(space) }
        else if tree?.frame != bounds { tree?.frame = bounds }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { launchVisiblePanes() }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        launchVisiblePanes()
    }

    func reset() {
        tree?.removeFromSuperview()
        tree = nil
        current = nil
        zoomed = nil
    }

    func show(_ space: Space, force: Bool = false) {
        self.space = space
        guard force || current != space.project.activeTab || zoomed != space.zoomed || tree == nil else {
            updateFocus()
            return
        }
        reset()
        current = space.project.activeTab
        zoomed = space.zoomed
        // A split constructed at zero size stays collapsed when AppKit assigns the first real frame.
        guard let tab = space.tab, space.available, bounds.width > 1, bounds.height > 1 else { return }
        let root = zoomed.map { Split.pane($0) } ?? tab.root
        let view = build(root, space: space)
        tree = view
        addSubview(view)
        view.frame = bounds
        if let pair = view as? TileSplit { pair.resizeSubviews(withOldSize: .zero) }
        updateFocus()
        launchVisiblePanes()
    }

    private func launchVisiblePanes() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let space = self.space, let tab = space.tab, space.available,
                  space.workspace == nil || space.workspace?.selected === space,
                  self.window != nil, !self.isHiddenOrHasHiddenAncestor else { return }
            self.layoutSubtreeIfNeeded()
            for key in tab.root.leaves {
                if let pane = space.panes[key], pane.isDescendant(of: self) { pane.launch() }
            }
        }
    }

    private func build(_ node: Split, space: Space) -> NSView {
        switch node {
        case .pane(let key):
            let pane: ShellPane
            if let existing = space.panes[key] { pane = existing }
            else {
                pane = ShellPane(key: key, directory: space.project.directory, space: space)
                space.panes[key] = pane
            }
            pane.removeFromSuperview()
            return pane
        case let .pair(vertical, fraction, first, second):
            let split = TileSplit(frame: bounds)
            split.isVertical = vertical
            split.dividerStyle = .thin
            split.fraction = fraction
            split.addArrangedSubview(build(first, space: space))
            split.addArrangedSubview(build(second, space: space))
            split.resizeSubviews(withOldSize: .zero)
            split.didAdjust = { [weak self] in
                guard let self, let tree = self.tree, let space = self.space, let index = space.tabIndex,
                      self.zoomed == nil, let layout = self.snapshot(tree) else { return }
                space.project.tabs[index].root = layout
            }
            return split
        }
    }

    private func snapshot(_ view: NSView) -> Split? {
        if let pane = view as? ShellPane { return .pane(pane.key) }
        guard let split = view as? TileSplit, split.subviews.count == 2,
              let first = snapshot(split.subviews[0]), let second = snapshot(split.subviews[1]) else { return nil }
        return .pair(vertical: split.isVertical, fraction: split.fraction, first: first, second: second)
    }

    func updateFocus() {
        guard let space, let tab = space.tab else { return }
        for key in tab.root.leaves {
            space.panes[key]?.setActive(key == tab.focused && tab.root.leaves.count > 1 && zoomed == nil)
        }
    }

    func focus(_ direction: UInt16) {
        guard let space, let tab = space.tab, let pane = space.currentPane, zoomed == nil else { return }
        let rect = convert(pane.bounds, from: pane)
        var point = CGPoint(x: rect.midX, y: rect.midY)
        switch direction {
        case 123: point.x = rect.minX - 3
        case 124: point.x = rect.maxX + 3
        case 125: point.y = rect.minY - 3
        case 126: point.y = rect.maxY + 3
        default: return
        }
        for id in tab.root.leaves {
            // An equal perpendicular split puts the midpoint on its one-point divider.
            guard let candidate = space.panes[id], candidate !== pane,
                  convert(candidate.bounds, from: candidate).insetBy(dx: -1, dy: -1).contains(point) else { continue }
            window?.makeFirstResponder(candidate.terminal)
            return
        }
    }
}

struct TerminalHost: NSViewRepresentable {
    let space: Space

    func makeNSView(context: Context) -> TerminalDeck { space.deck }

    func updateNSView(_ deck: TerminalDeck, context: Context) {
        deck.isHidden = space.canvasOpen || !space.available || space.gitCoversTerminal
        deck.show(space)
    }
}
