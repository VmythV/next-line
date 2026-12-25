import SwiftUI

struct SyncView: View {
    let space: Space
    let browser: GitBrowser
    let repo: Repository
    let branches: [GitBranch]
    private var git: GitPanelModel { space.git }
    private var sync: GitSync { browser.sync }
    private var pending: Bool { repo.merging || repo.rebasing || repo.changes.contains(where: \.conflict) }
    private struct Request: Equatable {
        let key: String
        let changes: [Change]
        let merging: Bool
        let ref: String
        let refresh: Int
    }

    var body: some View {
        let request = Request(key: repo.draftKey + repo.head + repo.upstream + String(repo.rebasing), changes: repo.changes,
                              merging: repo.merging, ref: sync.ref, refresh: browser.refresh)
        VStack(spacing: 0) {
            if !pending {
                sourceBar
                Divider()
            }
            if let issue = sync.problem {
                HStack {
                    Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                        .textSelection(.enabled).lineLimit(3).help(issue)
                    Spacer()
                    terminal
                }.padding(14)
            }
            if sync.loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let session = sync.session {
                MergeProgress(space: space, browser: browser, session: session)
            } else if let review = sync.review {
                comparison(review)
            } else {
                VStack(spacing: 10) {
                    if let source = sync.upstream {
                        Image(systemName: "arrow.down.circle").font(.system(size: 28)).foregroundStyle(Color.sea)
                        Text("先抓取并查看差异").font(.headline)
                        Text(source.endpoint.display).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                        if let stamp = space.project.lastFetch(repo, remote: source.endpoint.name) {
                            Text(stamp.summary).foregroundStyle(stamp.failed ? Color.orange : .secondary)
                        }
                        Text("默认仅快进。分支分叉时，需单独确认合并。").foregroundStyle(.secondary)
                    } else if !pending {
                        Text("在上方选择其他分支，查看合并前的差异。").foregroundStyle(.secondary)
                    }
                }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.task(id: request) { await sync.load(repo) }
            .onChange(of: sync.ref) { git.problem = nil; browser.notice = nil }
    }

    private var sourceBar: some View {
        @Bindable var sync = browser.sync
        return HStack(spacing: 10) {
            Picker("来源", selection: $sync.ref) {
                Text(repo.upstream.isEmpty ? "拉取上游" : "拉取 · \(repo.upstream)").tag("")
                Section("本地分支") {
                    ForEach(branches.filter { !$0.remote && !$0.current }) { Text($0.name).tag($0.ref) }
                }
                Section("远端跟踪分支 · 本地记录") {
                    ForEach(branches.filter(\.remote)) { Text($0.name).tag($0.ref) }
                }
                if !sync.ref.isEmpty && !branches.contains(where: { $0.ref == sync.ref }) { Text(sync.ref).tag(sync.ref) }
            }.frame(width: 274)
            Image(systemName: "arrow.right").foregroundStyle(.secondary)
            Label(repo.title, systemImage: "arrow.triangle.branch").fontWeight(.semibold)
            Text(String(repo.head.prefix(8))).monospaced().foregroundStyle(.secondary)
            Spacer()
            if sync.ref.isEmpty {
                Button(sync.review == nil ? "抓取并预览" : "重新抓取") {
                    sync.fetchForPull(repo, browser: browser, space: space)
                }.disabled(sync.upstream == nil || sync.loading)
            } else { Text("仅使用本地记录").foregroundStyle(.secondary) }
        }.lineLimit(1).truncationMode(.middle).padding(14).disabled(git.writing)
    }

    private var terminal: some View {
        Button("在仓库终端打开") { git.browser = nil; space.newTab(directory: repo.root) }
            .disabled(git.writing)
    }

    private func comparison(_ review: MergeReview) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    if review.diverged {
                        Label("分支已分叉，无法快进", systemImage: "arrow.triangle.branch").foregroundStyle(.orange)
                    } else if review.behind == 0 {
                        Label("当前分支已包含来源提交", systemImage: "checkmark.circle").foregroundStyle(Color.sea)
                    } else {
                        Label("可以快进 \(review.behind) 个提交", systemImage: "arrow.forward.circle").foregroundStyle(Color.sea)
                    }
                    Text("当前独有 \(review.ahead) · 来源独有 \(review.behind) · 两端差异 \(review.local.shortID) → \(review.source.tip.shortID)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if review.behind > 0 {
                    Button("保留当前状态") { git.browser = nil }
                    if review.needsCleanTree {
                        Button("先搁置改动…") { browser.tab = .stash }
                            .help("分叉合并前请先提交或搁置已跟踪文件的改动")
                    } else if review.diverged {
                        Button("合并…") {
                            let detail = "\(repo.id)\n\(review.source.name) · \(review.source.tip.shortID) → \(repo.title) · \(review.local.shortID)\n将修改当前工作树和暂存区，核对结果后再提交。"
                            if confirm("将来源合并到「\(repo.title)」？", detail, action: "开始合并") {
                                sync.integrate(review, allowDivergence: true, browser: browser, git: git)
                            }
                        }.buttonStyle(.borderedProminent)
                    } else {
                        Button(review.upstream == nil ? "快进合并" : "仅快进拉取") {
                            sync.integrate(review, allowDivergence: false, browser: browser, git: git)
                        }.buttonStyle(.borderedProminent)
                    }
                }
            }.padding(14).disabled(git.writing)
            Divider()
            CommitFiles(target: review.source.tip, base: review.local)
        }
    }
}

private struct MergeProgress: View {
    let space: Space
    let browser: GitBrowser
    let session: MergeSession
    @ViewState private var selected: String?
    private var git: GitPanelModel { space.git }
    private var sync: GitSync { browser.sync }

    var body: some View {
        let files = session.conflicts + session.repo.stagedChanges
        let current = files.first { $0.path == selected } ??
            session.conflicts.first { $0.path == git.currentPath } ?? files.first
        VStack(spacing: 0) {
            HStack {
                if let progress = session.rebase {
                    Text("变基 · \(progress.plan.branch) · 第 \(progress.processed)/\(progress.plan.steps.count) 条")
                        .fontWeight(.semibold).lineLimit(1)
                } else if let source = session.source {
                    Label("合并中 · \(source.prefix(8)) → \(session.repo.title)", systemImage: "arrow.triangle.merge")
                        .fontWeight(.semibold).lineLimit(1)
                } else { Text("解决工作树冲突").fontWeight(.semibold) }
                Spacer()
                Text("待解决 \(session.conflicts.count) · 已暂存 \(session.repo.stagedChanges.count)")
                    .foregroundStyle(session.conflicts.isEmpty ? Color.sea : .orange)
                Button("打开终端") { git.browser = nil; space.newTab(directory: session.repo.root) }
                if session.source != nil {
                    Button("中止合并…", role: .destructive) {
                        let detail = "\(session.repo.id)\n将尝试回到合并前的状态。此次合并结果、已暂存的解决方案和手动修改可能丢失。若存在自动搁置，Git 会尝试重新应用。"
                        if confirm("中止「\(session.repo.title)」的合并？", detail, action: "中止合并") {
                            sync.abort(session, browser: browser, git: git)
                        }
                    }
                }
            }.padding(14).disabled(git.writing)
            Divider()
            if let current {
                HSplitView {
                    List(files, selection: Binding(get: { current.id as String? }, set: { selected = $0 })) { file in
                        Label(file.path, systemImage: file.conflict ? "exclamationmark.triangle" : "checkmark.circle")
                            .foregroundStyle(file.conflict ? Color.orange : Color.sea)
                            .lineLimit(1).truncationMode(.middle).help(file.path).padding(.vertical, 4)
                    }.listStyle(.inset).frame(minWidth: 168, idealWidth: 232, maxWidth: 330)
                    VStack(spacing: 0) {
                        if current.conflict {
                            HStack {
                                Text(current.path).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button("解决冲突…") {
                                    Task { await sync.openConflict(current, in: session, browser: browser, git: git) }
                                }.buttonStyle(.borderedProminent).disabled(git.writing)
                            }.padding(12)
                            Divider()
                        }
                        ReadOnlyDiff { try await Git.diff(session.repo, change: current, staged: !current.conflict) }
                            .id(current)
                    }
                }
            } else {
                Text(session.rebase == nil ? "合并结果与当前提交的文件内容相同" : "没有已暂存的改动，请核对当前提交是否需要跳过。").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if session.source != nil { footer }
            if let progress = session.rebase {
                Divider()
                HStack {
                    Text(progress.plan.steps[progress.processed - 1].subject).lineLimit(1)
                    Spacer()
                    Button("中止变基…", role: .destructive) { advance(.abort) }
                    Button("跳过当前提交…") { advance(.skip) }
                    Button("继续变基…") { advance(.resume) }
                        .buttonStyle(.borderedProminent).disabled(!session.conflicts.isEmpty)
                }.padding(12).disabled(git.writing)
            }
        }
    }

    private func advance(_ command: RebaseCommand) {
        let warning = switch command {
        case .resume: "确认已核对暂存区和冲突结果，继续执行余下的变基计划。"
        case .skip: "将丢弃当前提交的改动和正在处理的冲突结果，继续执行余下的计划。"
        case .abort: "将返回变基前的分支与提交，变基期间的冲突解决和手动修改可能丢失。"
        }
        guard confirm("\(command.title)？", "\(session.repo.id)\n\(warning)", action: command.title) else { return }
        browser.perform(git, repo: session.repo, note: command == .abort ? "已中止变基" : "变基已完成，请核对历史") {
            try await Git.advanceRebase(session, command)
        }
    }

    private var footer: some View {
        @Bindable var sync = browser.sync
        return VStack(alignment: .leading, spacing: 9) {
            Divider()
            HStack(spacing: 12) {
                TextField("合并提交信息", text: $sync.message, axis: .vertical)
                    .lineLimit(1...4).textFieldStyle(.roundedBorder)
                Button("继续合并并提交") { sync.finish(session, browser: browser, git: git) }
                    .buttonStyle(.borderedProminent).disabled(!session.canContinue || sync.message.trimmed.isEmpty)
            }.padding(.horizontal, 14).padding(.bottom, 11)
        }.disabled(git.writing)
    }
}
