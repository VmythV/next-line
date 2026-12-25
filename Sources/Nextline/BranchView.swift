import SwiftUI

struct BranchView: View {
    let git: GitPanelModel
    let browser: GitBrowser
    let repo: Repository
    let branches: [GitBranch]
    private enum Grouping: String, CaseIterable {
        case all = "全部", recent = "最近", local = "本地", remote = "远端"
    }
    @ViewState private var group = Grouping.all
    @ViewState private var query = ""
    @ViewState private var selected: String?
    @ViewState private var baseline: String?

    private var filtered: [GitBranch] {
        let matches = branches.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        switch group {
        case .all: return matches
        case .recent: return matches.filter { $0.recent != nil }.sorted { ($0.recent ?? 0) < ($1.recent ?? 0) }
        case .local: return matches.filter { !$0.remote }
        case .remote: return matches.filter(\.remote)
        }
    }

    var body: some View {
        let items = filtered
        let current = items.first { $0.ref == selected } ?? items.first(where: \.current) ?? items.first
        HStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack {
                    TextField("搜索分支", text: $query).textFieldStyle(.roundedBorder)
                    Glyph("plus", "从当前位置新建并切换分支") {
                        browser.createBranch(repo, from: nil, git: git)
                    }.disabled(git.writing)
                }.padding(.horizontal, 11).padding(.top, 10)
                Picker("分支范围", selection: $group) {
                    ForEach(Grouping.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).padding(.horizontal, 11)
                List(items, selection: Binding(get: { current?.ref }, set: { selected = $0 })) { branch in
                    HStack(spacing: 7) {
                        Image(systemName: branch.current ? "checkmark.circle.fill" : !branch.occupiedPath.isEmpty ? "link" :
                                branch.remote ? "network" : "arrow.triangle.branch")
                            .foregroundStyle(branch.current ? Color.sea : .secondary).frame(width: 15)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(branch.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                            Text(branch.tip.subject).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                    }.help(branch.occupiedPath.isEmpty ? branch.name : branch.occupiedPath).padding(.vertical, 4)
                }.listStyle(.inset).accessibilityLabel("分支列表")
            }.frame(width: 264)
            Divider()
            if let current {
                detail(current)
            } else {
                VStack(spacing: 12) {
                    Text(branches.isEmpty ? "还没有分支提交" : group == .remote ? "本地没有匹配的远端跟踪分支" : "没有匹配的分支")
                        .foregroundStyle(.secondary)
                    Button("从当前位置新建分支…") { browser.createBranch(repo, from: nil, git: git) }.disabled(git.writing)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func detail(_ branch: GitBranch) -> some View {
        let choices = branches.filter { $0.ref != branch.ref }
        let base = choices.first { $0.ref == (baseline ?? "refs/heads/" + repo.branch) }
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(branch.name, systemImage: branch.remote ? "network" : "arrow.triangle.branch")
                        .font(.headline).lineLimit(1).truncationMode(.middle).help(branch.ref)
                    if branch.current { Text("当前分支").foregroundStyle(Color.sea) }
                    Spacer()
                    Button("查看历史") { browser.showHistory(repo.id, branch: branch.ref) }
                    Button("新建并切换…") { browser.createBranch(repo, from: branch.tip, git: git) }
                    if branch.remote {
                        Button("检出并跟踪…") {
                            let initial = String(branch.name.split(separator: "/", maxSplits: 1).last ?? "")
                            if let name = askName("跟踪 \(branch.name) 的本地分支名", initial: initial) {
                                browser.switchTo(.track(name, from: branch), repo: repo, git: git)
                            }
                        }.buttonStyle(.borderedProminent)
                    } else if !branch.current && branch.occupiedPath.isEmpty {
                        Button("切换分支") { browser.switchTo(.local(branch), repo: repo, git: git) }
                            .buttonStyle(.borderedProminent)
                    }
                }.disabled(git.writing)
                if !branch.occupiedPath.isEmpty {
                    HStack {
                        Label("其他工作树正在使用", systemImage: "link")
                        Text(branch.occupiedPath).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(branch.occupiedPath)
                        Button("在 Finder 打开") { NSWorkspace.shared.open(URL(fileURLWithPath: branch.occupiedPath)) }
                    }.foregroundStyle(.secondary)
                }
                HStack {
                    Text(branch.tip.shortID).monospaced().textSelection(.enabled)
                    Text(branch.tip.subject).lineLimit(1).help(branch.tip.subject)
                    Spacer()
                    Text(branch.tip.date, format: .dateTime.year().month().day().hour().minute())
                }.foregroundStyle(.secondary)
                HStack {
                    Picker("比较起点", selection: Binding(get: { base?.ref ?? "" }, set: { baseline = $0 })) {
                        Text("上一提交").tag("")
                        ForEach(choices) { Text($0.name).tag($0.ref) }
                    }.frame(maxWidth: 254)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    Text(branch.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    if !branch.current {
                        Spacer()
                        Button("合并到当前…") {
                            browser.sync.ref = branch.ref
                            browser.tab = .sync
                        }.disabled(git.writing)
                    }
                }
            }.padding(14)
            Divider()
            CommitFiles(target: branch.tip, base: base?.tip)
        }
    }
}
