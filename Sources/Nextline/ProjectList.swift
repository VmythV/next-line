import SwiftUI

struct ProjectList: View {
    @Bindable var workspace: Workspace
    @FocusState private var focused: Bool
    @AppStorage("useMetal") private var metal = false
    @ViewState private var editingPrompt = false

    private var projects: [Space] {
        workspace.spaces.filter { item in
            item.project.archived == workspace.showArchive &&
            (workspace.projectFilter.isEmpty || item.project.name.localizedCaseInsensitiveContains(workspace.projectFilter) ||
             item.project.path.localizedCaseInsensitiveContains(workspace.projectFilter))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索项目", text: $workspace.projectFilter).textFieldStyle(.plain).focused($focused)
                if !workspace.projectFilter.isEmpty {
                    Glyph("xmark.circle.fill", "清空项目搜索", size: 12) {
                        workspace.projectFilter = ""
                        focused = true
                    }.foregroundStyle(.secondary)
                }
            }.font(.system(size: 12)).padding(.horizontal, 9).frame(height: 31)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
                .padding(.horizontal, 12).padding(.top, 12)
            HStack(spacing: 8) {
                Button { workspace.showOverview(.today) } label: {
                    Label("今天要做", systemImage: "sun.max").foregroundStyle(Color.sea)
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).help("今天要做  ⌘0")
                Glyph("doc.text.magnifyingglass", "跨项目搜索  ⇧⌘O") { workspace.showOverview(.search) }
            }.font(.system(size: 13, weight: .medium)).padding(.leading, 18).padding(.trailing, 9).padding(.top, 10)
            Divider().padding(.horizontal, 12).padding(.top, 9)
            HStack {
                Text(workspace.showArchive ? "已归档" : "本地项目")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Glyph("plus", "添加项目  ⌘O") { workspace.chooseFolder() }
            }.padding(.leading, 16).padding(.trailing, 9).padding(.top, 12).padding(.bottom, 4)
            let visible = projects
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(visible) { item in row(item, among: visible) }
                }.padding(.horizontal, 9)
            }.overlay {
                if visible.isEmpty {
                    VStack(spacing: 10) {
                        Text(workspace.projectFilter.isEmpty ? "暂无已归档项目" : "没有匹配的项目")
                            .font(.callout).foregroundStyle(.secondary)
                        if !workspace.projectFilter.isEmpty {
                            Button("清空搜索") {
                                workspace.projectFilter = ""
                                focused = true
                            }.buttonStyle(.link)
                        }
                    }
                }
            }
            if !workspace.showArchive {
                Button { workspace.chooseFolder() } label: {
                    Label("添加项目", systemImage: "folder.badge.plus")
                        .frame(maxWidth: .infinity, alignment: .leading).frame(height: 32).contentShape(Rectangle())
                }.buttonStyle(.plain).padding(.horizontal, 17).padding(.bottom, 6)
            }
            Divider()
            HStack(spacing: 10) {
                Button {
                    workspace.showArchive.toggle()
                    workspace.projectFilter = ""
                } label: {
                    Label(workspace.showArchive ? "返回项目" : "已归档项目",
                          systemImage: workspace.showArchive ? "arrow.left" : "archivebox")
                }.buttonStyle(.plain).font(.system(size: 12))
                Spacer()
                Menu {
                    ThemePicker(theme: $workspace.theme)
                    Divider()
                    Toggle("新终端启用 Metal 绘制", isOn: $metal)
                    Button("当前项目的拆解提示词…") { editingPrompt = true }
                    Divider()
                    Button(workspace.backingUp ? "正在备份…" : "立即备份所有项目") { workspace.backup(manual: true) }
                        .disabled(workspace.backingUp)
                    Button("在 Finder 显示本地数据") { NSWorkspace.shared.open(workspace.store.directory) }
                    Menu("导出当前项目") {
                        Button("Markdown…") { workspace.exportNotebook(json: false) }
                        Button("JSON…") { workspace.exportNotebook(json: true) }
                    }
                } label: { Image(systemName: "gearshape") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 20).help("偏好设置")
            }.foregroundStyle(.secondary).padding(.horizontal, 16).frame(height: 35)
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.26))
        .onChange(of: workspace.focusSearch) { focused = true }
        .sheet(isPresented: $editingPrompt) { PromptTemplateView(space: workspace.selected) }
    }

    private func row(_ item: Space, among visible: [Space]) -> some View {
        let project = item.project
        let active = item === workspace.selected
        let duplicate = visible.contains { $0.id != item.id && $0.project.name == project.name }
        return Button {
            if project.archived {
                item.project.archived = false
                workspace.showArchive = false
            }
            workspace.select(item)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: project.archived ? "arrow.uturn.backward" : project.isHome ? "house" : (active ? "folder.fill" : "folder"))
                    .font(.system(size: 14, weight: .medium)).frame(width: 18)
                    .foregroundStyle(active ? Color.sea : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(project.name).font(.system(size: 13, weight: active ? .semibold : .regular))
                    if duplicate { Text(project.directory.deletingLastPathComponent().shortPath).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 2)
                if !item.available { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                else if item.taskCount > 0 {
                    Text("\(item.taskCount)").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1).truncationMode(.middle).padding(.horizontal, 10).padding(.vertical, 8)
            .background(active ? Color.sea.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(project.archived ? "恢复 \(project.name)" : project.path)
        .contextMenu {
            Button("在 Finder 中显示") { NSWorkspace.shared.open(project.directory) }.disabled(!item.available)
            if !item.available { Button("重新授权…") { workspace.reauthorize(item) } }
            Button("复制路径") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(project.path, forType: .string) }
            if !project.isHome {
                Divider()
                Button("重命名…") {
                    if let name = askName("项目显示名称", initial: project.name) { item.project.name = name }
                }
                Button("重新定位…") { workspace.chooseFolder(moving: item) }
                if project.archived {
                    Button("恢复项目") { item.project.archived = false; workspace.showArchive = false }
                } else { Button("归档项目…") { workspace.archive(item) } }
            }
        }
    }
}
