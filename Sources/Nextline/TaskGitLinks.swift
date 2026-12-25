import SwiftUI

struct TaskGitLink: Codable, Identifiable, Equatable, Sendable {
    let repository: String
    var worktreeID: String?
    let reference: String
    var branch: Bool { reference.hasPrefix("refs/heads/") || reference.hasPrefix("refs/remotes/") }
    var label: String {
        if branch { return String(reference.split(separator: "/").dropFirst(2).joined(separator: "/")) }
        return String(reference.prefix(10))
    }
    var id: String { (worktreeID ?? repository) + "\0" + reference }

    init(_ repo: Repository, reference: String) {
        repository = repo.root.lastPathComponent
        worktreeID = repo.worktree?.identity
        self.reference = reference
    }

    func resolve(_ repos: [Repository]) -> Repository? {
        guard let worktreeID else { return nil }
        return repos.first { $0.worktree?.identity == worktreeID && $0.failure == nil }
    }

    func history(in repo: Repository) async throws -> HistoryFilter {
        guard resolve([repo]) != nil else { throw UserError("原工作树已移除或变化。") }
        _ = try await Git.checked(repo)
        if branch {
            guard try await Git.branches(repo).contains(where: { $0.ref == reference }) else {
                throw UserError("原分支已不存在，请重新选择。")
            }
            return HistoryFilter(branch: reference)
        }
        let filter = HistoryFilter(hash: reference)
        guard [40, 64].contains(reference.count), reference.allSatisfy(\.isHexDigit),
              try await Git.history(repo, filter: filter).commits.first?.oid == reference else {
            throw UserError("在当前仓库的可见历史中找不到这条提交。")
        }
        return filter
    }
}

extension Editor {
    func toggleLink(_ link: TaskGitLink) {
        guard !entry.state.isIdea, !entry.archived else { return }
        var links = entry.gitLinks ?? []
        if links.contains(where: { $0.id == link.id }) {
            links.removeAll { $0.id == link.id }
        } else {
            guard let space, link.resolve(space.git.repositories) != nil else { return }
            links.append(link)
        }
        binding(\.gitLinks).wrappedValue = links.isEmpty ? nil : links
    }
}

extension Space {
    func viewLink(_ link: TaskGitLink) async {
        guard let repo = link.resolve(git.repositories) else { message = "当前项目找不到原工作树。"; return }
        do {
            let filter = try await link.history(in: repo)
            guard workspace?.selected === self, link.resolve(git.repositories)?.worktree == repo.worktree else { return }
            guard !git.busy, git.batch == nil, git.browser == nil, !git.managing else {
                message = "请先关闭当前 Git 操作窗口。"
                return
            }
            if !gitShowing() { toggleGit() }
            git.openBrowser(.history, repo: repo)
            git.browser?.filter = filter
            if !link.branch { git.browser?.selectedID = repo.id + "\0" + link.reference }
        } catch { message = error.localizedDescription }
    }
}

struct TaskGitLinks: View {
    let space: Space
    let editor: Editor
    @Binding var destination: TaskGitLink?
    @Environment(\.dismiss) private var dismiss
    @ViewState private var selected = ""
    @ViewState private var branches = true
    @ViewState private var query = ""
    @ViewState private var choices: [(TaskGitLink, String)] = []
    @ViewState private var error: String?
    @ViewState private var loading = false
    @ViewState private var count = 60
    @ViewState private var more = false

    private var repos: [Repository] { space.git.repositories.filter { $0.worktree != nil && $0.failure == nil } }
    private var repo: Repository? { repos.first { $0.id == selected } ?? repos.first }
    private var links: [TaskGitLink] { editor.entry.gitLinks ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("关联 Git · \(editor.entry.displayTitle)").font(.headline).lineLimit(1)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("只保存关联。不会切换分支、改写仓库或改变任务状态。").foregroundStyle(.secondary)
            if !links.isEmpty {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(links) { link in
                            let target = link.resolve(repos)
                            HStack {
                                Label(target.map(space.project.repoPath) ?? link.repository, systemImage: "folder")
                                    .lineLimit(1).truncationMode(.middle)
                                Text(link.label).lineLimit(1).truncationMode(.middle).help(link.reference)
                                Spacer()
                                if target == nil { Text("工作树不可用").foregroundStyle(.secondary) }
                                else {
                                    Button("查看历史") { destination = link; dismiss() }
                                }
                                if !editor.entry.archived {
                                    Glyph("minus.circle", "解除关联") { editor.toggleLink(link) }
                                }
                            }
                        }
                    }.padding(9)
                }.frame(height: min(105, 18 + CGFloat(links.count) * 30))
                .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            }
            Divider()
            if let repo {
                HStack {
                    Picker("仓库", selection: Binding(get: { repo.id }, set: { selected = $0 })) {
                        ForEach(repos) { Text(space.project.repoPath($0)).tag($0.id) }
                    }.frame(maxWidth: 235)
                    Picker("类型", selection: $branches) {
                        Text("分支").tag(true)
                        Text("提交").tag(false)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 126)
                    TextField(branches ? "分支名称" : "提交说明或编号", text: $query)
                }
                if let error { Text(error).foregroundStyle(.orange).lineLimit(2) }
                List {
                    ForEach(choices, id: \.0.id) { link, title in
                        let added = links.contains { $0.id == link.id }
                        HStack {
                            Label(link.label, systemImage: link.branch ? "arrow.triangle.branch" : "number")
                                .lineLimit(1).truncationMode(.middle)
                            Text(title).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            Button(added ? "已关联" : "关联") { editor.toggleLink(link) }
                                .disabled(added || editor.entry.archived)
                        }.padding(.vertical, 3)
                    }
                    if more { Button("更多提交") { count += 60 } }
                }.overlay {
                    if loading { ProgressView().controlSize(.small) }
                    else if choices.isEmpty && error == nil {
                        VStack(spacing: 8) {
                            Text("未找到匹配记录").foregroundStyle(.secondary)
                            if !query.isEmpty { Button("清空搜索") { query = "" } }
                        }
                    }
                }
                .task(id: [repo.draftKey, repo.head, query, String(branches), String(count)]) {
                    await load(repo)
                }
            } else {
                ContentUnavailableView("没有可用的仓库", systemImage: "folder",
                    description: Text(space.project.isHome ? "添加本地项目后可关联分支和提交。" : "可在当前项目的 Git 面板中管理仓库。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.padding(20).frame(width: 638, height: 442)
    }

    private func load(_ repo: Repository) async {
        loading = true
        error = nil
        choices = []
        more = false
        let term = query.trimmed
        do {
            if !term.isEmpty { try await Task.sleep(for: .milliseconds(200)) }
            if branches {
                let list = try await Git.branches(repo)
                try Task.checkCancellation()
                choices = list.filter { term.isEmpty || $0.name.localizedCaseInsensitiveContains(term) }
                    .map { (TaskGitLink(repo, reference: $0.ref), $0.current ? "当前" : $0.remote ? "远端" : "本地") }
            } else {
                let hash = (4...64).contains(term.count) && term.allSatisfy(\.isHexDigit)
                let filter = hash ? HistoryFilter(hash: term) : HistoryFilter(keyword: term)
                let page = try await Git.history(repo, filter: filter, count: count)
                try Task.checkCancellation()
                choices = page.commits.map { (TaskGitLink(repo, reference: $0.oid), $0.subject) }
                more = page.more
            }
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        loading = false
    }
}
