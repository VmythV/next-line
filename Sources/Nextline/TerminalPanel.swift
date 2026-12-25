import SwiftUI

struct TerminalPanel: View {
    @Bindable var space: Space
    let workspace: Workspace

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing: 1) {
                            ForEach(space.project.tabs) { tab in
                                tabItem(tab)
                            }
                            Glyph("plus", "新建终端标签页  ⌘T", size: 12) { space.newTab() }
                                .padding(.horizontal, 5).disabled(!space.available)
                        }
                    }
                    .scrollIndicators(.hidden)
                    .onChange(of: space.project.activeTab) { _, id in if let id { proxy.scrollTo(id) } }
                }
                Divider().frame(height: 15)
                Glyph("rectangle.split.2x1", "向右分屏  ⌘D", size: 14) { space.split(vertical: true) }
                Glyph("rectangle.split.1x2", "向下分屏  ⇧⌘D", size: 14) { space.split(vertical: false) }
                if (space.tab?.root.leaves.count ?? 0) > 1 {
                    Glyph(space.zoomed == nil ? "arrow.up.left.and.down.right.magnifyingglass" : "arrow.down.right.and.arrow.up.left",
                          "放大或还原当前窗格  ⇧⌘↩") { space.toggleZoom() }
                }
                Menu {
                    Button("新建终端") { space.newTab() }
                    Divider()
                    ForEach(space.project.tabs) { tab in
                        Button { space.showTab(tab.id) } label: {
                            if tab.id == space.project.activeTab { Label(tab.title, systemImage: "checkmark") }
                            else { Text(tab.title) }
                        }
                    }
                    Divider()
                    Button("清除回滚记录") { space.currentPane?.terminal.clearScrollback() }
                    Button("重新打开窗格") { space.restart() }
                    Button("关闭窗格") { space.closePane() }
                } label: { Image(systemName: "ellipsis").frame(width: 22, height: 24) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 25).help("终端选项")
            }
            .foregroundStyle(.secondary)
            .padding(.trailing, 10).frame(height: 40).background(Color.primary.opacity(0.045))
            ZStack {
                TerminalHost(space: space)
                if !space.available || space.project.tabs.isEmpty {
                    VStack(spacing: 15) {
                        Image(systemName: space.available ? "terminal" : "folder.badge.questionmark").font(.system(size: 31))
                        if space.available {
                            Button("新建终端") { space.newTab() }
                        } else {
                            Text("项目目录不可用").font(.headline)
                            Text(space.project.path).font(.callout).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                            HStack {
                                Button("重新授权…") { workspace.reauthorize(space) }
                                Button("重新定位…") { workspace.chooseFolder(moving: space) }
                            }
                        }
                    }.foregroundStyle(.secondary)
                }
            }
        }
        .background(Color.panel)
    }

    private func tabItem(_ tab: ShellTab) -> some View {
        let active = space.project.activeTab == tab.id
        let exited = !space.ended.isDisjoint(with: tab.root.leaves)
        let unread = !space.newOutput.isDisjoint(with: tab.root.leaves)
        return HStack(spacing: 7) {
            Image(systemName: exited ? "stop.circle" : "chevron.right.square")
                .foregroundStyle(exited ? Color.orange : active ? .sea : .secondary)
            Text(tab.title).font(.system(size: 12, weight: active ? .medium : .regular)).lineLimit(1)
                .frame(maxWidth: 150).fixedSize()
            if unread { Circle().fill(Color.sea).frame(width: 6, height: 6) }
            Button { space.closePane(tabID: tab.id) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .medium)).frame(width: 18, height: 22)
                    .contentShape(Rectangle()).opacity(0.68)
            }.buttonStyle(.plain).help("关闭标签页  ⇧⌘W")
        }
        .foregroundStyle(active ? Color.primary : .secondary)
        .padding(.leading, 13).padding(.trailing, 7).frame(height: 40)
        .background(active ? Color.panel : Color.clear)
        .overlay(alignment: .top) { if active { Color.sea.frame(height: 2) } }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { space.rename(tab) }
        .onTapGesture { if !active { space.showTab(tab.id) } else { space.focusTerminal() } }
        .help("\(space.project.path) · \(tab.root.leaves.count) 个窗格")
        .contextMenu {
            Button("重命名…") { space.rename(tab) }
            Button("新建标签页") { space.newTab() }
            Button("关闭标签页") { space.closePane(tabID: tab.id) }
        }
        .draggable(tab.id.uuidString)
        .dropDestination(for: String.self) { ids, _ in
            guard let value = ids.first, let id = UUID(uuidString: value) else { return false }
            return space.moveTab(id, to: tab.id)
        }
        .id(tab.id)
    }
}
