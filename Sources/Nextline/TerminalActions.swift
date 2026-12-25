import AppKit
import SwiftTerm

extension Space {
    var tabIndex: Int? { project.tabs.firstIndex { $0.id == project.activeTab } }
    var tab: ShellTab? { tabIndex.map { project.tabs[$0] } }
    var currentPane: ShellPane? { tab.flatMap { panes[$0.focused] } }
    var runningCount: Int { panes.values.filter(\.running).count }
    var terminalFocused: Bool { deck.window?.firstResponder is LocalProcessTerminalView }

    func focusTerminal(unlessEditing: Bool = false) {
        if gitCoversTerminal { git.enlarged = false }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.workspace == nil || self.workspace?.selected === self,
                  !unlessEditing || !self.editingInspector,
                  !self.canvasOpen, let window = self.deck.window,
                  let pane = self.currentPane, !self.deck.isHiddenOrHasHiddenAncestor,
                  pane.isDescendant(of: self.deck) else { return }
            window.makeFirstResponder(pane.terminal)
            if self.workspace?.gitWindow?.isKeyWindow == true { window.makeKeyAndOrderFront(nil) }
            self.deck.updateFocus()
        }
    }

    func focused(_ view: LocalProcessTerminalView) {
        guard let index = tabIndex, let key = panes.first(where: { $0.value.terminal === view })?.key,
              project.tabs[index].root.leaves.contains(key) else { return }
        if project.tabs[index].focused != key { project.tabs[index].focused = key }
        newOutput.remove(key)
        deck.updateFocus()
    }

    func showTab(_ id: UUID) {
        guard let tab = project.tabs.first(where: { $0.id == id }) else { return }
        if let old = self.tab, old.id != id {
            for key in old.root.leaves { watchOutput(key) }
        }
        project.activeTab = id
        zoomed = nil
        for key in tab.root.leaves {
            newOutput.remove(key)
            panes[key]?.terminal.setProcessOutputHandler(nil)
            panes[key]?.isHidden = false
        }
        deck.show(self, force: true)
        focusTerminal()
    }

    private func watchOutput(_ key: UUID) {
        guard let pane = panes[key] else { return }
        pane.terminal.setProcessOutputHandler { [weak self] in
            Task { @MainActor in
                guard let self, let inactive = self.panes[key], !inactive.isDescendant(of: self.deck) else { return }
                inactive.terminal.setProcessOutputHandler(nil)
                self.newOutput.insert(key)
            }
        }
    }

    func cycle(_ step: Int) {
        guard let i = tabIndex else { return }
        showTab(project.tabs[(i + step + project.tabs.count) % project.tabs.count].id)
    }

    func newTab(directory: URL? = nil) {
        guard project.accessible else { refreshAccess(); return }
        if let directory, !Project.accessible(directory.path) {
            message = "仓库目录已不可用，请重新定位。"
            return
        }
        available = true
        var number = project.tabs.count + 1
        while project.tabs.contains(where: { $0.title == "终端 \(number)" }) { number += 1 }
        let new = ShellTab(title: directory?.lastPathComponent ?? "终端 \(number)")
        if let directory {
            panes[new.focused] = ShellPane(key: new.focused, directory: directory, space: self)
        }
        project.tabs.insert(new, at: (tabIndex ?? -1) + 1)
        showTab(new.id)
    }

    func rename(_ tab: ShellTab) {
        if let index = project.tabs.firstIndex(where: { $0.id == tab.id }),
           let name = askName("重命名终端标签", initial: tab.title) { project.tabs[index].title = name }
    }

    func moveTab(_ id: UUID, to target: UUID) -> Bool {
        guard let from = project.tabs.firstIndex(where: { $0.id == id }),
              let to = project.tabs.firstIndex(where: { $0.id == target }), from != to else { return false }
        let item = project.tabs.remove(at: from)
        project.tabs.insert(item, at: to)
        return true
    }

    func split(vertical: Bool) {
        guard let active = currentPane, let index = tabIndex, let tab else { return }
        guard project.accessible else { refreshAccess(); return }
        guard zoomed == nil else { message = "先还原当前窗格，再继续分屏。"; return }
        guard vertical ? active.bounds.width >= 302 : active.bounds.height >= 176 else {
            message = "空间不足，请放大窗口或新建标签页。"; return
        }
        let key = UUID()
        let inherited = active.currentDirectory.flatMap { $0.inside(project.directory) ? $0 : nil }
        let cwd = inherited ?? project.directory
        if inherited == nil { message = "新窗格从项目根目录启动 · \(cwd.shortPath)" }
        let pair = Split.pair(vertical: vertical, fraction: 0.5, first: .pane(tab.focused), second: .pane(key))
        guard let root = tab.root.replacing(tab.focused, with: pair) else { return }
        panes[key] = ShellPane(key: key, directory: cwd, space: self)
        project.tabs[index].root = root
        project.tabs[index].focused = key
        deck.show(self, force: true)
        focusTerminal()
    }

    func toggleZoom() {
        guard let tab, tab.root.leaves.count > 1 else { return }
        zoomed = zoomed == nil ? tab.focused : nil
        deck.show(self, force: true)
        focusTerminal()
    }

    func restart() {
        guard project.accessible else { refreshAccess(); return }
        guard let pane = currentPane, let tab else { return }
        guard Project.accessible(pane.directory.path) else {
            message = "启动目录已不可用，请新建终端或重新定位项目。"
            return
        }
        guard !pane.running || confirm("重新打开「\(tab.title)」的当前窗格？", "只结束当前终端会话及其前台程序。", action: "重新打开") else { return }
        let key = tab.focused
        pane.stop()
        ended.remove(key)
        panes[key] = ShellPane(key: key, directory: pane.directory, space: self)
        deck.show(self, force: true)
        focusTerminal()
    }

    func closePane(tabID: UUID? = nil, confirmation: @MainActor (String, String, String) -> Bool = confirm) {
        guard let i = project.tabs.firstIndex(where: { $0.id == (tabID ?? project.activeTab) }) else { return }
        let tab = project.tabs[i]
        let ids = tabID == nil ? [tab.focused] : tab.root.leaves
        let live = ids.filter { panes[$0]?.running == true }.count
        let label = tabID == nil ? "窗格" : "标签页"
        let details = tab.root.leaves.enumerated().compactMap { index, id -> String? in
            guard ids.contains(id), let pane = panes[id] else { return nil }
            return "窗格 \(index + 1) · \(pane.running ? "运行中" : "未运行") · \((pane.currentDirectory ?? pane.directory).shortPath)"
        }
        guard live == 0 || confirmation("关闭「\(tab.title)」\(label)？",
                                         "将关闭 \(ids.count) 个窗格，结束其中 \(live) 个运行中的会话。\n\n" +
                                            details.joined(separator: "\n"), "关闭") else { return }
        for id in ids {
            panes.removeValue(forKey: id)?.stop()
            ended.remove(id)
            newOutput.remove(id)
        }
        if tabID == nil, let root = tab.root.replacing(tab.focused, with: nil), let first = root.leaves.first {
            let next = tab.root.leaves.firstIndex(of: tab.focused) ?? 0
            project.tabs[i].root = root
            project.tabs[i].focused = root.leaves.indices.contains(next) ? root.leaves[next] : root.leaves.last ?? first
        } else {
            project.tabs.remove(at: i)
            if project.activeTab == tab.id {
                project.activeTab = project.tabs.isEmpty ? nil : project.tabs[min(i, project.tabs.count - 1)].id
            } else { return }
        }
        zoomed = nil
        if let active = project.activeTab { showTab(active) }
        else { deck.show(self, force: true) }
    }
}
