import SwiftUI

struct GitStrip: View {
    @Bindable var space: Space
    private var git: GitPanelModel { space.git }
    var body: some View {
        HStack(spacing: 10) {
            Button { space.toggleGit() } label: {
                HStack(spacing: 9) {
                    Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: 13, weight: .semibold))
                    Text("Git").fontWeight(.semibold)
                    if git.scanning {
                        Text("正在查找仓库…").foregroundStyle(.secondary)
                    } else if git.repositories.isEmpty {
                        Text(space.project.isHome ? "选择本地项目查看改动" : "未关联仓库").foregroundStyle(.secondary)
                    } else {
                        Text("\(git.repositories.count) 个仓库").foregroundStyle(.secondary)
                        if git.changedCount > 0 {
                            Circle().fill(Color.orange).frame(width: 6, height: 6)
                            Text("\(git.changedCount) 个有变化")
                        }
                        if git.repositories.contains(where: { $0.failure != nil }) { Image(systemName: "exclamationmark.triangle") }
                    }
                    Spacer()
                    if let repo = git.activeRepo, !repo.branch.isEmpty {
                        Image(systemName: "arrow.triangle.branch")
                        Text(repo.title).font(.system(size: 11, design: .monospaced)).lineLimit(1)
                    }
                    Text("⌘9").foregroundStyle(.secondary)
                    Image(systemName: space.project.gitVisible ? "chevron.down" : "chevron.up")
                }
                .contentShape(Rectangle()).frame(height: 35)
            }.buttonStyle(.plain).help("展开或收起 Git  ⌘9")
        }
        .font(.system(size: 12)).padding(.horizontal, 15)
        .overlay(alignment: .top) { Color.hairline.frame(height: 1) }
    }
}

struct GitTool: View {
    @Bindable var space: Space
    @FocusState private var focused: Bool
    private var git: GitPanelModel { space.git }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label("本地变更", systemImage: "square.stack.3d.up").fontWeight(.semibold)
                    .onTapGesture(count: 2) { git.enlarged.toggle() }
                Spacer()
                if !space.project.isHome {
                    if let repo = git.activeRepo {
                        Glyph("scope", "定位当前终端所在的仓库") {
                            if let match = git.locate(space.currentPane?.currentDirectory) { git.choose(match) }
                            else { space.message = "无法核实当前目录，请从左侧选择仓库。" }
                        }
                        Button("在新终端打开") { space.newTab(directory: repo.root) }
                    }
                    Button("添加仓库…") { addRepository() }
                    Glyph("arrow.clockwise", "重新发现仓库并刷新") { git.start(space.project) }
                }
                Glyph(git.enlarged ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                      git.enlarged ? "还原 Git" : "放大 Git", size: 11) { git.enlarged.toggle() }
                Glyph("xmark", "收起 Git", size: 11) { space.toggleGit() }
            }.controlSize(.small).padding(.horizontal, 12).frame(height: 36)
            Divider()
            if git.repositories.isEmpty {
                VStack(spacing: 7) {
                    Text(space.project.isHome ? "主目录不自动扫描仓库" : git.scanning ? "正在查找仓库…" : "暂未关联 Git 仓库")
                    Text(space.project.isHome ? "添加本地项目后查看仓库。" : "可以添加已有工作树，不会自动初始化仓库。")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(git.repositories) { repo in
                                Button { git.choose(repo); focused = true } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack {
                                            Image(systemName: "folder").foregroundStyle(.secondary)
                                            Text(repo.root.lastPathComponent).fontWeight(.medium).lineLimit(1)
                                            Spacer()
                                            Text("\(repo.changes.count)").monospacedDigit()
                                        }
                                        Text(repo.failure == nil ? repo.title : "读取失败")
                                            .foregroundStyle(repo.failure == nil ? Color.secondary : Color.red).lineLimit(1).font(.caption)
                                        if git.repositories.contains(where: { $0.id != repo.id && $0.root.lastPathComponent == repo.root.lastPathComponent }) {
                                            Text(repo.root.deletingLastPathComponent().shortPath).font(.caption2)
                                                .lineLimit(1).truncationMode(.head).foregroundStyle(.secondary)
                                        }
                                    }.padding(8)
                                        .background(repo.id == git.activeRepo?.id ? Color.sea.opacity(0.12) : .clear,
                                                    in: RoundedRectangle(cornerRadius: 6))
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain).help(repo.id)
                                    .contextMenu {
                                        Button("在新标签页打开") { space.newTab(directory: repo.root) }
                                        Button("在 Finder 中显示") { NSWorkspace.shared.open(repo.root) }
                                        Button("解除关联") {
                                            space.project.ignoredRepos.append(repo.id)
                                            space.project.includedRepos.removeAll { $0 == repo.id }
                                            git.start(space.project)
                                        }
                                    }
                            }
                        }.padding(6)
                    }.frame(minWidth: 125, idealWidth: 190, maxWidth: 320)
                    if let repo = git.activeRepo {
                        files(repo).frame(minWidth: 170, idealWidth: 275, maxWidth: 420)
                        if let failure = repo.failure {
                            Text(failure).foregroundStyle(.secondary).textSelection(.enabled).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else if git.currentPath == nil {
                            Text(repo.dirty ? "选择文件查看差异" : "工作树干净")
                                .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            DiffView(content: git.preview).id((git.currentPath ?? "") + String(git.staged))
                        }
                    }
                }
            }
        }.font(.system(size: 12)).background(Color.panel)
        .focusable().focused($focused).focusEffectDisabled()
        .onAppear {
            git.setVisible(true)
            if git.focusOnOpen { focused = true; git.focusOnOpen = false }
        }
        .onDisappear { git.setVisible(false) }
        .onChange(of: focused) { git.focused = focused }
        .onKeyPress(.upArrow) { step(-1) }
        .onKeyPress(.downArrow) { step(1) }
        .onKeyPress(.space) { git.enlarged.toggle(); return .handled }
    }

    private func step(_ direction: Int) -> KeyPress.Result {
        guard let repo = git.activeRepo else { return .ignored }
        let rows = repo.changes.filter(\.conflict).map { ($0, false) } +
                   repo.changes.filter(\.staged).map { ($0, true) } +
                   repo.changes.filter(\.unstaged).map { ($0, false) } +
                   repo.changes.filter(\.untracked).map { ($0, false) }
        guard !rows.isEmpty else { return .ignored }
        let index = rows.firstIndex { $0.0.path == git.currentPath && $0.1 == git.staged }
        let next = min(rows.count - 1, max(0, (index ?? -1) + direction))
        git.show(repo, rows[next].0, staged: rows[next].1)
        return .handled
    }

    private func files(_ repo: Repository) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    group("冲突", repo, repo.changes.filter(\.conflict))
                    group("已暂存", repo, repo.changes.filter(\.staged), staged: true)
                    group("未暂存", repo, repo.changes.filter(\.unstaged))
                    group("未跟踪", repo, repo.changes.filter(\.untracked))
                }.padding(.horizontal, 6)
            }.onChange(of: (git.currentPath ?? "") + (git.staged ? "#i" : "#w")) { _, id in
                if git.currentPath != nil { proxy.scrollTo(id) }
            }
        }
    }

    @ViewBuilder private func group(_ label: String, _ repo: Repository, _ list: [Change], staged: Bool = false) -> some View {
        if !list.isEmpty {
            Text(label + " · \(list.count)").font(.caption).foregroundStyle(.secondary).padding(.leading, 6).padding(.top, 9)
            ForEach(list) { change in
                Button { git.show(repo, change, staged: staged); focused = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: change.conflict ? "exclamationmark.triangle" : "doc")
                            .foregroundStyle(change.conflict ? Color.red : Color.secondary)
                        Text(change.path).lineLimit(1).truncationMode(.middle)
                        Spacer()
                    }
                    .padding(.vertical, 4).padding(.horizontal, 6)
                    .background(git.currentPath == change.path && git.staged == staged ? Color.sea.opacity(0.12) : .clear,
                                in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).help(change.path)
                    .id(change.path + (staged ? "#i" : "#w"))
                    .contextMenu {
                        Button("复制相对路径") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(change.path, forType: .string)
                        }
                        Button("在 Finder 中显示") {
                            NSWorkspace.shared.activateFileViewerSelecting([repo.root.appendingPathComponent(change.path)])
                        }
                    }
            }
        }
    }

    private func addRepository() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = space.project.directory
        guard panel.runModal() == .OK, let url = panel.url?.resolvingSymlinksInPath() else { return }
        guard FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path) else {
            space.message = "请选择 Git 工作树根目录。"; return
        }
        if !url.inside(space.project.directory),
           !confirm("关联项目外的 Git 仓库？", url.path, action: "关联仓库") { return }
        space.project.ignoredRepos.removeAll { $0 == url.path }
        if !space.project.includedRepos.contains(url.path) { space.project.includedRepos.append(url.path) }
        git.start(space.project)
    }
}

struct DiffView: View {
    let content: String
    var body: some View {
        let lines = content.split(separator: "\n", omittingEmptySubsequences: false)
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(lines.indices, id: \.self) { i in
                    let line = lines[i]
                    Text(line.isEmpty ? " " : String(line)).font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(line.hasPrefix("@@") ? Color.blue : .primary)
                        .padding(.horizontal, 7).padding(.vertical, 1.5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(line.first == "+" ? Color.green.opacity(0.13) : line.first == "-" ? Color.red.opacity(0.12) : .clear)
                }
            }.textSelection(.enabled).padding(.vertical, 6)
        }.frame(minWidth: 200, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
