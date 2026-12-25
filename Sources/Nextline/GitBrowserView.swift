import SwiftUI

struct GitBrowserView: View {
    let space: Space
    @Bindable var browser: GitBrowser
    @ViewState private var branches: [GitBranch]?
    @ViewState private var branchError: String?
    private var git: GitPanelModel { space.git }
    private var history: Bool { browser.tab == .history }
    private var repo: Repository? {
        history ? git.repositories.first { $0.id == browser.historyID } : git.activeRepo
    }
    private var selection: Binding<String> {
        Binding(get: { history ? browser.historyID : git.activeRepo?.id ?? "" }, set: { id in
            git.problem = nil
            browser.notice = nil
            if history { browser.showHistory(id) }
            else if let target = git.repositories.first(where: { $0.id == id }) {
                browser.sync.ref = ""
                git.choose(target)
            }
        })
    }

    var body: some View {
        let frame = space.gitWindow?.frame.size ?? CGSize(width: 1080, height: 720)
        @Bindable var sync = browser.sync
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Picker("仓库", selection: selection) {
                    if history && git.repositories.count > 1 { Text("全部仓库").tag("") }
                    ForEach(git.repositories) { item in
                        let name = space.project.repoName(item)
                        let duplicate = git.repositories.contains { $0.id != item.id && space.project.repoName($0) == name }
                        Text(duplicate ? space.project.repoPath(item) : name).tag(item.id)
                    }
                }.labelsHidden().frame(width: 152).accessibilityLabel("选择仓库")
                Spacer()
                Picker("Git 操作", selection: $browser.tab) {
                    ForEach(GitBrowser.Tab.allCases, id: \.self) { tab in
                        Text(tab == .sync && frame.width < 950 ? "同步" : tab.rawValue).tag(tab).help(tab.rawValue)
                    }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                HStack(spacing: 10) {
                    if git.writing { ProgressView().controlSize(.small) }
                    Glyph("arrow.clockwise", "刷新当前视图") {
                        git.enqueue(repo.map { [$0.id] } ?? git.repositories.map(\.id))
                        git.problem = nil
                        browser.notice = nil
                        browser.refresh += 1
                    }
                    Button("关闭") { git.browser = nil }.keyboardShortcut(.cancelAction)
                }.frame(width: 116, alignment: .trailing)
            }.disabled(git.writing).padding(.horizontal, 16).frame(height: 49)
            HStack(spacing: 10) {
                if let repo {
                    Label(repo.title, systemImage: "arrow.triangle.branch").foregroundStyle(Color.sea).fontWeight(.medium)
                    Text(repo.root.shortPath).truncationMode(.middle).help(repo.id).textSelection(.enabled)
                    Spacer()
                    if let tree = repo.worktree, git.repositories.contains(where: { $0.id != repo.id && $0.worktree?.commonDirectory == tree.commonDirectory }) {
                        Label("关联工作树", systemImage: "link").help("分支和搁置记录与关联工作树共享")
                    }
                    Text(repo.failure != nil ? "读取失败" : repo.dirty ? "\(repo.changes.count) 项改动" : "工作树干净")
                } else {
                    Label("\(git.repositories.count) 个仓库 · 按提交时间排列", systemImage: "clock")
                    Spacer()
                    Text("点仓库名查看各自的提交图")
                }
            }.lineLimit(1).foregroundStyle(.secondary).padding(.horizontal, 18).padding(.bottom, 11)
            Divider()
            Group {
                if history {
                    GitHistoryView(git: git, browser: browser, repo: repo, branches: branches ?? [])
                } else if let repo, repo.worktree != nil {
                    if browser.tab == .sync || (browser.tab == .rebase && repo.rebasing) {
                        SyncView(space: space, browser: browser, repo: repo, branches: branches ?? [])
                    } else if browser.tab == .rebase {
                        RebaseView(git: git, browser: browser, repo: repo).id(repo.draftKey)
                    } else if browser.tab == .worktrees {
                        WorktreesView(space: space, browser: browser, repo: repo, branches: branches ?? []).id(repo.draftKey)
                    } else if browser.tab == .stash {
                        StashView(git: git, browser: browser, repo: repo).id(repo.draftKey)
                    } else if let branches {
                        BranchView(git: git, browser: browser, repo: repo, branches: branches).id(repo.draftKey)
                    } else if branchError == nil {
                        ProgressView("正在读取分支…")
                    } else { Color.clear }
                } else {
                    Text(repo?.failure ?? "请重新选择仓库。").foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.panel)
            if let error = git.problem ?? branchError {
                Divider()
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).lineLimit(3).help(error).textSelection(.enabled)
                    Spacer()
                    if !history {
                        Button("查看改动") { git.browser = nil }
                        if browser.tab == .branches || (browser.tab == .sync && repo?.merging != true && repo?.rebasing != true) {
                            Button("先搁置…") { browser.tab = .stash }
                        }
                    }
                    if branchError != nil {
                        Button("重试") { browser.refresh += 1 }
                    } else {
                        Button("取消") { git.problem = nil }
                    }
                }.disabled(git.writing).padding(12)
            } else if let note = browser.notice {
                Divider()
                Label(note, systemImage: "checkmark.circle.fill").foregroundStyle(Color.sea)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.font(.system(size: 12)).tint(Color.sea).interactiveDismissDisabled(git.writing)
            .frame(width: min(994, max(760, frame.width - 68)), height: min(614, max(398, frame.height - 82)))
            .onChange(of: git.writing) { if !git.writing && browser.tab != .sync { browser.refresh += 1 } }
            .sheet(item: $sync.editing) { conflict in
                ConflictView(conflict: conflict, browser: browser, git: git)
                    .frame(width: min(972, max(734, frame.width - 92)), height: min(588, max(380, frame.height - 108)))
            }
            .onChange(of: browser.tab) { git.problem = nil; browser.notice = nil }
            .task(id: [repo?.draftKey, repo?.head, browser.tab.rawValue, String(browser.refresh),
                       sync.review?.upstream == nil ? nil : sync.review?.source.tip.oid]) {
                branches = nil
                branchError = nil
                guard browser.tab != .stash, browser.tab != .rebase, let repo, repo.worktree != nil else { return }
                do {
                    let result = try await Git.branches(repo)
                    if !Task.isCancelled { branches = result }
                } catch { if !Task.isCancelled { branchError = error.localizedDescription } }
            }
    }
}

extension GitBrowser {
    func createBranch(_ repo: Repository, from commit: GitCommit?, git: GitPanelModel) {
        let start = commit?.shortID ?? repo.title
        guard let name = askName("\(repo.root.lastPathComponent) · 从 \(start) 新建并切换分支", initial: "") else { return }
        switchTo(.create(name, from: commit), repo: repo, git: git)
    }
}
