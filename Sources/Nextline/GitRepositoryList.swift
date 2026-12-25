import SwiftUI

struct GitRepositoryList: View {
    let space: Space
    let sections: [GitListing]
    let focusList: () -> Void
    @FocusState private var searching: Bool
    private var git: GitPanelModel { space.git }

    var body: some View {
        @Bindable var git = space.git
        VStack(spacing: 0) {
            if git.repositories.count > 1 || git.view.filter != .all {
                HStack(spacing: 4) {
                    Picker("浏览范围", selection: Binding(get: { git.view.scope ?? "" }, set: { id in
                        git.view.scope = id.isEmpty ? nil : id
                        if let repo = git.repositories.first(where: { $0.id == id }) { git.choose(repo) }
                        focusList()
                    })) {
                        Text("全部仓库 · \(git.repositories.count)").tag("")
                        ForEach(git.repositories) { repo in
                            let label = space.project.repoName(repo)
                            let duplicate = git.repositories.contains { $0.id != repo.id && space.project.repoName($0) == label }
                            Text(duplicate ? space.project.repoPath(repo) : label).tag(repo.id)
                        }
                    }.labelsHidden().frame(maxWidth: .infinity).accessibilityLabel("浏览范围")
                    Menu {
                        Picker("仓库状态", selection: $git.view.filter) {
                            ForEach(RepositoryFilter.allCases, id: \.self) { filter in Text(filter.rawValue).tag(filter) }
                        }.pickerStyle(.inline)
                    } label: {
                        Image(systemName: git.view.filter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                            .foregroundStyle(git.view.filter == .all ? Color.secondary : .sea)
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 22)
                        .accessibilityLabel("筛选仓库").help(git.view.filter.rawValue)
                }.controlSize(.small).padding(.horizontal, 8).padding(.top, 7)
            }
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索仓库、分支或文件", text: $git.view.query)
                    .textFieldStyle(.plain).focused($searching).onSubmit { focusList() }
                    .onExitCommand { git.view.query = ""; focusList() }
                if !git.view.query.isEmpty {
                    Glyph("xmark.circle.fill", "清除搜索", size: 12) {
                        git.view.query = ""
                        searching = true
                    }.foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 7).frame(height: 26)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6)).padding(7)
            if git.view.filter != .all {
                HStack {
                    Text(git.view.filter.rawValue + " · \(sections.count)").foregroundStyle(Color.sea)
                    Spacer()
                    if !sections.isEmpty {
                        Button("清除筛选") { git.clearFilters() }.buttonStyle(.plain).foregroundStyle(Color.sea)
                    }
                }.font(.caption).padding(.horizontal, 10).padding(.bottom, 6)
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(sections) { section in
                            row(section.repo).id(section.id)
                        }
                    }.padding(6)
                }.onChange(of: git.selectedID) { if let id = git.selectedID { proxy.scrollTo(id) } }
            }
        }
    }

    private func row(_ repo: Repository) -> some View {
        let selected = git.activeRepo?.id == repo.id
        let label = space.project.repoName(repo)
        let path = space.project.repoPath(repo)
        let conflicts = repo.changes.filter(\.conflict).count
        let untracked = repo.changes.filter(\.untracked).count
        let unstaged = repo.changes.filter(\.unstaged).count
        let linked = repo.worktree.map { tree in
            git.repositories.contains { $0.id != repo.id && $0.worktree?.commonDirectory == tree.commonDirectory }
        } ?? false
        return HStack(alignment: .top, spacing: 6) {
            if git.repositories.count > 1 {
                Toggle("选择仓库 \(repo.id)", isOn: Binding(get: { git.selectedRepos.contains(repo.id) }, set: { included in
                    if included { git.selectedRepos.insert(repo.id) } else { git.selectedRepos.remove(repo.id) }
                    focusList()
                })).toggleStyle(.checkbox).labelsHidden().controlSize(.small).padding(.top, 1)
                    .help("勾选参与提交、推送或抓取的仓库").disabled(git.busy)
            }
            VStack(alignment: .leading, spacing: 3) {
                Button { git.choose(repo); focusList() } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Image(systemName: linked ? "link" : "folder").foregroundStyle(.secondary)
                            Text(label).fontWeight(.semibold)
                            Spacer(minLength: 2)
                            if conflicts > 0 {
                                Label("\(conflicts)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            } else {
                                Text("\(Set(repo.changes.map(\.path)).count)").monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                        if path != label { Text(path).font(.caption2).foregroundStyle(.secondary).truncationMode(.head) }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help((linked ? "关联工作树\n" : "") + repo.id)
                Button { git.openBrowser(.branches, repo: repo) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.branch")
                        Text(repo.failure == nil ? repo.title : "读取失败").truncationMode(.middle)
                        Spacer(minLength: 0)
                        if repo.rebasing { Text("变基中").foregroundStyle(.orange) }
                        else if repo.merging { Text("合并中").foregroundStyle(.orange) }
                        else if repo.trackingKnown { Text("↑\(repo.ahead) ↓\(repo.behind)").monospacedDigit().fixedSize() }
                    }.font(.caption).foregroundStyle(repo.failure == nil ? Color.sea : .red).contentShape(Rectangle())
                }.buttonStyle(.plain).help(repo.failure ?? "管理分支 · \(repo.title)\n相对于 \(repo.upstreamLabel)")
                    .disabled(git.busy || repo.worktree == nil)
                if repo.worktree != nil {
                    let stamp = space.project.lastFetch(repo)
                    HStack(spacing: 4) {
                        Image(systemName: stamp?.failed == true ? "exclamationmark.triangle" : "arrow.down.circle")
                        Text(repo.upstreamLabel).truncationMode(.middle)
                        if stamp?.failed == true { Text("可能过期").fixedSize() }
                        else if let date = stamp?.success { Text(date, format: .relative(presentation: .numeric)) }
                    }.font(.caption2).foregroundStyle(stamp?.failed == true ? Color.orange : .secondary)
                        .help(repo.upstreamLabel + "\n" + (stamp.map { "\($0.remote) · \($0.summary)" } ?? "暂无抓取记录"))
                    if repo.dirty {
                        Text("暂存 \(repo.stagedChanges.count)  未暂存 \(unstaged)  未跟踪 \(untracked)")
                            .font(.caption2).monospacedDigit().foregroundStyle(.secondary).minimumScaleFactor(0.82)
                    }
                    if !repo.uninitializedModules.isEmpty {
                        Label("未初始化子模块 · \(repo.uninitializedModules.count)", systemImage: "shippingbox")
                            .font(.caption2).foregroundStyle(.secondary).help(repo.uninitializedModules.joined(separator: "\n"))
                    }
                }
            }
        }.lineLimit(1).padding(8).background(selected ? Color.sea.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contextMenu {
            Button("仅查看此仓库") { git.clearFilters(); git.view.scope = repo.id; git.choose(repo) }
            Button("在新标签页打开") { space.newTab(directory: repo.root) }.disabled(repo.worktree == nil)
            Button("在 Finder 中显示") { NSWorkspace.shared.open(repo.root) }
            Divider()
            Button("设置别名…") {
                if let alias = askName("仓库别名 · \(path)", initial: label) {
                    if space.project.gitAliases == nil { space.project.gitAliases = [:] }
                    space.project.gitAliases?[repo.id] = alias == repo.root.lastPathComponent ? nil : alias
                }
            }
            if space.project.gitAliases?[repo.id] != nil {
                Button("恢复原名") { space.project.gitAliases?[repo.id] = nil }
            }
            Button("解除关联") { space.ignoreRepository(repo) }.disabled(git.busy)
        }
    }
}
