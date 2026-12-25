import SwiftUI

struct GitHistoryView: View {
    let git: GitPanelModel
    @Bindable var browser: GitBrowser
    let repo: Repository?
    let branches: [GitBranch]

    private struct Query: Hashable {
        let filter: HistoryFilter
        let repos: [String]
        let refresh: Int
    }

    var body: some View {
        let repos = repo.map { [$0] } ?? git.repositories
        let query = Query(filter: browser.filter, repos: repos.map { $0.draftKey + $0.head }, refresh: browser.refresh)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if repo != nil {
                    Picker("分支", selection: $browser.filter.branch) {
                        Text("全部分支").tag("")
                        ForEach(branches) { Text($0.name).tag($0.ref) }
                        if !browser.filter.branch.isEmpty && !branches.contains(where: { $0.ref == browser.filter.branch }) {
                            Text(browser.filter.branch).tag(browser.filter.branch)
                        }
                    }.frame(maxWidth: 155).labelsHidden()
                }
                TextField("关键词", text: $browser.filter.keyword)
                TextField("作者", text: $browser.filter.author).frame(maxWidth: 125)
                TextField("提交编号", text: $browser.filter.hash).frame(maxWidth: 125)
                TextField("仓库相对路径", text: $browser.filter.path)
                Glyph("xmark.circle", "清除筛选") { browser.filter = HistoryFilter() }
                    .disabled(browser.filter == HistoryFilter())
            }.textFieldStyle(.roundedBorder).padding(.horizontal, 13).frame(height: 50)
            Divider()
            Timeline(git: git, browser: browser, repos: repos).id(query)
        }
    }
}

private struct Timeline: View {
    let git: GitPanelModel
    @Bindable var browser: GitBrowser
    let repos: [Repository]
    @ViewState private var page = 0
    private var single: Bool { repos.count == 1 }

    var body: some View {
        let current = browser.commits.first { $0.id == browser.selectedID } ?? browser.commits.first
        let graph = CommitGraph(single ? browser.commits : [])
        GeometryReader { geometry in
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    List(browser.commits, selection: $browser.selectedID) { commit in
                        HStack(spacing: 8) {
                            if let row = graph.rows[commit.oid] {
                                CommitGraphCell(row: row, width: graph.width)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    if !single {
                                        Button(commit.repo.root.lastPathComponent) { browser.showHistory(commit.repo.id) }
                                            .buttonStyle(.link).fontWeight(.medium).help(commit.repo.id)
                                    }
                                    Text(commit.subject.isEmpty ? "无摘要" : commit.subject).fontWeight(.medium)
                                    Spacer(minLength: 0)
                                }
                                HStack(spacing: 6) {
                                    Text(commit.shortID).monospaced()
                                    Text(commit.author)
                                    Spacer(minLength: 2)
                                    Text(commit.date, format: .dateTime.month().day().hour().minute())
                                }.font(.caption).foregroundStyle(.secondary)
                                if !commit.refs.isEmpty {
                                    Label(commit.refs, systemImage: "arrow.triangle.branch").font(.caption).foregroundStyle(Color.sea)
                                }
                            }.lineLimit(1).padding(.vertical, 6).help(commit.subject + "\n" + commit.refs)
                        }.listRowInsets(EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6))
                    }.listStyle(.inset).accessibilityLabel("提交历史")
                    if !browser.failures.isEmpty {
                        ScrollView {
                            ForEach(repos) { repo in
                                if let issue = browser.failures[repo.id] {
                                    Text("\(repo.root.lastPathComponent) · \(issue)").foregroundStyle(.orange)
                                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }.padding(8).frame(maxHeight: 80)
                    }
                    Divider()
                    HStack {
                        Text("\(browser.commits.count) 条提交").foregroundStyle(.secondary)
                        Spacer()
                        if browser.loading {
                            ProgressView().controlSize(.small)
                        } else if !browser.more.isEmpty {
                            Button("加载更多") { page += 1 }
                        }
                    }.padding(.horizontal, 13).frame(height: 38)
                }.frame(width: min(388, max(294, geometry.size.width * 0.39)))
                Divider()
                if let current {
                    detail(current)
                } else {
                    Text(browser.loading ? "正在读取历史…" : "没有匹配的提交").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }.task(id: page) { await browser.loadHistory(repos, append: page > 0) }
    }

    private func detail(_ commit: GitCommit) -> some View {
        let sameRepo = browser.base?.belongs(to: commit.repo) == true
        let base = sameRepo && browser.base?.oid != commit.oid ? browser.base : nil
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(commit.subject).font(.headline).lineLimit(2).textSelection(.enabled)
                    Spacer()
                    Button("新建并切换…") { browser.createBranch(commit.repo, from: commit, git: git) }
                        .disabled(git.writing)
                }
                HStack {
                    Text(commit.shortID).monospaced().textSelection(.enabled).help(commit.oid)
                    Text(commit.author)
                    Spacer()
                    Text(commit.date, format: .dateTime.year().month().day().hour().minute().second())
                }.foregroundStyle(.secondary).lineLimit(1)
                if !single {
                    Text("\(commit.repo.root.shortPath) · \(commit.repo.title)").foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(commit.repo.id)
                }
                HStack {
                    if let start = browser.base {
                        if base != nil {
                            Text("\(start.shortID) → \(commit.shortID)").monospaced().foregroundStyle(Color.sea)
                        } else {
                            Text(sameRepo ? "请选择同仓库的另一条提交" : "不能跨仓库比较").foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("取消比较") { browser.base = nil }
                    } else {
                        Button("设为比较起点") { browser.base = commit }
                        if commit.parents.count > 1 { Text("相对第一父提交").foregroundStyle(.secondary) }
                        Spacer()
                        if !commit.refs.isEmpty {
                            Text(commit.refs).lineLimit(1).truncationMode(.middle).help(commit.refs).foregroundStyle(Color.sea)
                        }
                    }
                }
            }.padding(14)
            Divider()
            CommitFiles(target: commit, base: base)
        }
    }
}
