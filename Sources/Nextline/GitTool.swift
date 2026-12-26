import SwiftUI

struct GitStrip: View {
    @Bindable var space: Space
    private var git: GitPanelModel { space.git }
    var body: some View {
        HStack(spacing: 10) {
            Button {
                if space.workspace?.gitFloating == true && space.project.gitVisible {
                    space.workspace?.showGitWindow(focus: true)
                } else { space.toggleGit() }
            } label: {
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
                        if git.repositories.contains(where: { $0.changes.contains(where: \.conflict) }) {
                            Label("有冲突", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        if git.repositories.contains(where: { $0.failure != nil }) { Image(systemName: "exclamationmark.triangle") }
                    }
                    Spacer()
                    if let repo = git.activeRepo, !repo.branch.isEmpty {
                        Image(systemName: "arrow.triangle.branch")
                        Text(repo.title).font(.system(size: 11, design: .monospaced)).lineLimit(1)
                    }
                    Text("⌘9").foregroundStyle(.secondary)
                    Image(systemName: space.workspace?.gitFloating == true ? "macwindow.on.rectangle" :
                            space.gitShowing() ? "chevron.down" : "chevron.up")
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
    var floating = false
    @FocusState private var focused: Bool
    @ViewState private var choosingRepo = false
    private var git: GitPanelModel { space.git }
    var body: some View {
        @Bindable var git = space.git
        VStack(spacing: 0) {
            toolbar
            Divider()
            if let problem = git.problem, git.batch == nil, git.browser == nil {
                HStack {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    Text(problem).lineLimit(3).textSelection(.enabled).help(problem)
                    Spacer()
                    Glyph("xmark", "关闭提示", size: 10) { git.problem = nil }
                }.padding(.horizontal, 12).padding(.vertical, 3).background(Color.orange.opacity(0.09))
            } else if let last = git.lastBatch {
                HStack {
                    let success = last.completed.count == last.rows.count
                    Image(systemName: last.executing ? "clock" : success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(success || last.executing ? Color.sea : .orange)
                    if let row = last.rows.first, last.rows.count == 1, !last.executing {
                        Text("\(row.name) · \(row.note)").lineLimit(1).help(row.note)
                    } else {
                        Text(last.executing ? "正在\(last.kind.rawValue) · 已成功 \(last.completed.count) 个" : last.summary).lineLimit(1)
                    }
                    Button(last.executing ? "查看进度" : "查看结果") { git.batch = last }.buttonStyle(.link)
                    if last.rows.count == 1, let result = last.rows.first?.result, !last.executing {
                        Button("查看历史") { git.openHistory(result) }.buttonStyle(.link)
                    }
                    Spacer()
                    if !last.executing {
                        Glyph("xmark", "关闭提示", size: 10) { git.lastBatch = nil; space.project.gitSummary = nil }
                    }
                }.padding(.horizontal, 12).padding(.vertical, 3).background(Color.sea.opacity(0.08))
            } else if let summary = space.project.gitSummary {
                HStack {
                    Text("上次操作 · \(summary)").foregroundStyle(.secondary)
                    Spacer()
                    Glyph("xmark", "关闭摘要", size: 10) { space.project.gitSummary = nil }
                }.padding(.horizontal, 12)
            }
            if git.repositories.isEmpty {
                VStack(spacing: 7) {
                    Text(space.project.isHome ? "主目录不自动扫描仓库" : git.scanning ? "正在查找仓库…" : "暂未关联 Git 仓库")
                    Text(space.project.isHome ? "添加本地项目后查看仓库。" : "可以添加已有工作树，不会自动初始化仓库。")
                        .font(.caption).foregroundStyle(.secondary)
                    if !space.project.isHome { Button("管理仓库…") { git.managing = true } }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let sections = git.listing(in: space.project)
                let hasFiles = sections.contains { !$0.files.isEmpty }
                HSplitView {
                    if !git.enlarged || git.currentPath == nil {
                        GitRepositoryList(space: space, sections: sections) { focused = true }
                            .frame(minWidth: 172, idealWidth: 209, maxWidth: 235)
                        if hasFiles {
                            GitFileList(space: space, sections: sections) { focused = true }
                                .frame(minWidth: 145, idealWidth: 214, maxWidth: 269)
                        }
                    }
                    if let repo = git.activeRepo {
                        if !sections.contains(where: { section in
                            section.id == repo.id && (git.currentPath == nil || section.files.contains { $0.path == git.currentPath })
                        }) {
                            VStack(spacing: 8) {
                                Text(sections.isEmpty ? "没有匹配的仓库或文件" : "选择仓库或文件查看改动").foregroundStyle(.secondary)
                                Button("清除筛选") { git.clearFilters() }.buttonStyle(.plain).foregroundStyle(Color.sea)
                            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else if let failure = repo.failure {
                            VStack(spacing: 9) {
                                Text(failure).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(5).help(failure)
                                HStack {
                                    Button("重新检测") { git.enqueue([repo.id]) }
                                    Button("管理仓库…") { git.managing = true }.disabled(git.busy)
                                }
                            }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else if git.selectedChange?.conflict == true || (git.currentPath == nil && (repo.merging || repo.rebasing || repo.changes.contains(where: \.conflict))) {
                            VStack(spacing: 9) {
                                Text(repo.rebasing ? "变基尚未完成" : repo.merging ? "合并尚未完成" : "工作树存在冲突")
                                Button(repo.rebasing ? "处理变基…" : "处理冲突与合并…") { git.openBrowser(repo.rebasing ? .rebase : .sync) }
                                    .buttonStyle(.borderedProminent).disabled(git.busy)
                            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else if git.currentPath == nil {
                            if hasFiles {
                                Text("选择文件查看差异").foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else {
                                VStack(spacing: 8) {
                                    Label("工作树干净", systemImage: "checkmark.circle")
                                        .foregroundStyle(Color.sea).fontWeight(.medium)
                                    if !repo.head.isEmpty && repo.head != "(initial)" {
                                        Button("查看提交历史") { git.openBrowser(.history, repo: repo) }
                                            .controlSize(.small).disabled(git.busy)
                                    }
                                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        } else if let change = git.selectedChange, let diff = git.displayedDiff {
                            let unstage = git.staged
                            DiffView(space: space, path: change.path, diff: diff, unstage: unstage, busy: git.busy) { line in
                                git.write(repo) {
                                    try await Git.changeHunk(repo, change: change, unstage: unstage, preview: diff, line: line)
                                }
                            }.id(git.selectedRowID)
                        } else {
                            Text(git.preview.isEmpty ? "正在读取差异…" : git.preview)
                                .foregroundStyle(.secondary).textSelection(.enabled).padding()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
            }
        }.font(.system(size: 12)).background(Color.panel)
        .focusable().focused($focused).focusEffectDisabled()
        .onAppear { git.setVisible(true) }
        .onDisappear {
            if !space.project.gitVisible || space.workspace?.gitFloating == floating { git.setVisible(false) }
        }
        .task(id: git.focusRequested) {
            guard git.focusRequested else { return }
            // Let SwiftUI mount the focus target before consuming a shortcut.
            await Task.yield()
            guard !Task.isCancelled, git.focusRequested, space.workspace?.gitFloating == floating else { return }
            git.focusRequested = false
            focused = true
        }
        .onChange(of: git.view) { space.project.gitView = git.view }
        .onChange(of: focused) { git.focused = focused }
        .sheet(isPresented: $git.managing) { RepositoryManager(space: space) }
        .sheet(item: $git.batch, onDismiss: { if floating || !space.terminalFocused { focused = true } }) { batch in
            GitBatchView(space: space, batch: batch)
        }
        .sheet(item: $git.browser, onDismiss: { if floating || !space.terminalFocused { focused = true } }) { browser in
            GitBrowserView(space: space, browser: browser)
        }
        .onKeyPress(.upArrow) { focused && git.step(-1, in: space.project) ? .handled : .ignored }
        .onKeyPress(.downArrow) { focused && git.step(1, in: space.project) ? .handled : .ignored }
        .onKeyPress(.space) {
            guard focused else { return .ignored }
            git.enlarged.toggle()
            return .handled
        }
    }

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            controls(compact: false)
            controls(compact: true)
        }.controlSize(.small).padding(.horizontal, 12).frame(height: 36)
            .popover(isPresented: $choosingRepo) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("无法定位当前终端，请选择仓库").font(.headline)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(git.repositories) { repo in
                                Button {
                                    if git.focusRepository(at: repo.root) { choosingRepo = false }
                                } label: {
                                    Label(space.project.repoPath(repo), systemImage: "folder")
                                        .lineLimit(1).truncationMode(.middle)
                                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5).contentShape(Rectangle())
                                }.buttonStyle(.plain).disabled(repo.worktree == nil).help(repo.id)
                            }
                        }
                    }.frame(height: min(230, CGFloat(git.repositories.count) * 33))
                }.padding(15).frame(width: 315)
            }
    }

    private func controls(compact: Bool) -> some View {
        HStack(spacing: 6) {
            if compact && !git.marked.isEmpty {
                Text(git.selectedRepos.isEmpty ? "变更" : "已选 \(git.selectedRepos.count)").fontWeight(.semibold)
            } else {
                Label(git.selectedRepos.isEmpty ? "本地变更" : "已选 \(git.selectedRepos.count) 个仓库",
                      systemImage: "square.stack.3d.up").fontWeight(.semibold).lineLimit(1)
                    .onTapGesture(count: 2) { git.enlarged.toggle() }
            }
            if !git.selectedRepos.isEmpty {
                Glyph("xmark.circle", "清空仓库选择", size: 11) { git.selectedRepos.removeAll() }.disabled(git.busy)
            }
            if !compact, git.activeRepo != nil {
                Divider().frame(height: 15)
                browserButtons.fixedSize().disabled(git.busy)
                Menu("抓取") { fetchButtons }.fixedSize().disabled(git.busy)
            }
            if git.busy { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
            if !space.project.isHome {
                if let repo = git.activeRepo {
                    if !git.marked.isEmpty {
                        Button(compact ? "暂存 \(git.marked.count) 项" : "暂存所选 \(git.marked.count) 项") {
                            git.changeFiles(repo, repo.changes.filter { git.marked.contains($0.path) && $0.canStage }, unstage: false)
                        }.fixedSize().disabled(git.busy)
                    }
                    let count = git.selectedRepos.count
                    HStack(spacing: 6) {
                        Button { git.openBatch(.commit) } label: {
                            Label(count == 0 ? "提交预览 · \(repo.stagedChanges.count)" : "提交 \(count) 个仓库", systemImage: "checkmark.circle")
                        }.help("查看已暂存文件并填写提交信息  ⌘K")
                        Button { git.openBatch(.push) } label: {
                            Label(count == 0 ? "推送预览" : "推送 \(count) 个仓库", systemImage: "arrow.up.circle")
                        }.help("选择目标并核对待推送提交  ⇧⌘K")
                    }.fixedSize().disabled(git.busy || (count == 0 && repo.worktree == nil))
                    Divider().frame(height: 15)
                    if !compact {
                        Glyph("scope", "定位当前终端所在的仓库") { locate() }
                        Glyph("terminal", "在新终端打开") { space.newTab(directory: repo.root) }
                    }
                }
                if compact {
                    Menu {
                        if let repo = git.activeRepo {
                            browserButtons.disabled(git.busy)
                            Menu("抓取") { fetchButtons }.disabled(git.busy)
                            Divider()
                            Button("定位当前终端所在的仓库") { locate() }
                            Button("在新终端打开") { space.newTab(directory: repo.root) }
                        }
                        Button("管理仓库…") { git.managing = true }.disabled(git.busy)
                        Button("重新发现仓库并刷新") { git.start(space.project) }.disabled(git.busy)
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("更多仓库操作")
                } else {
                    Glyph("folder.badge.plus", "管理仓库…") { git.managing = true }.disabled(git.busy)
                    Glyph("arrow.clockwise", "重新发现仓库并刷新") { git.start(space.project) }.disabled(git.busy)
                }
            }
            Glyph(floating ? "rectangle.bottomthird.inset.filled" : "macwindow.on.rectangle",
                  floating ? "停靠到底部" : "在独立窗口打开 Git") { space.workspace?.floatGit(!floating) }
            Glyph(git.enlarged ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                  git.enlarged ? "还原 Git" : "放大 Git", size: 11) { git.enlarged.toggle() }
            Glyph("xmark", "收起 Git", size: 11) { space.toggleGit() }
        }
    }

    @ViewBuilder private var fetchButtons: some View {
        if let repo = git.activeRepo {
            Button("当前仓库 · \(repo.root.lastPathComponent)…") { git.openBatch(.fetch, rows: [GitBatch.Row(repo)]) }
        }
        if !git.selectedRepos.isEmpty {
            Button("已选 \(git.selectedRepos.count) 个仓库…") { git.openBatch(.fetch) }
        }
        if git.repositories.count > 1 {
            Button("全部 \(git.repositories.count) 个仓库…") { git.openBatch(.fetch, rows: git.repositories.map { GitBatch.Row($0) }) }
        }
    }

    @ViewBuilder private var browserButtons: some View {
        ForEach(GitBrowser.Tab.allCases, id: \.self) { tab in
            Button(tab.rawValue) { git.openBrowser(tab) }.disabled(tab != .history && git.activeRepo?.worktree == nil)
        }
    }

    private func locate() {
        guard git.batch == nil, git.browser == nil else { return }
        choosingRepo = !git.focusRepository(at: space.currentPane?.currentDirectory)
    }
}
