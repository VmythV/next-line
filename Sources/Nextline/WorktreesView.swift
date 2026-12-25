import SwiftUI

struct WorktreesView: View {
    let space: Space
    let browser: GitBrowser
    let repo: Repository
    let branches: [GitBranch]
    @ViewState private var rows: [WorktreeRow]?
    @ViewState private var existing = ""
    @ViewState private var newBranch = ""
    @ViewState private var folder = ""

    private var git: GitPanelModel { space.git }
    private var available: [GitBranch] { branches.filter { !$0.remote && !$0.current && $0.occupiedPath.isEmpty } }
    private var source: GitBranch? { available.first { $0.ref == existing } }
    private var name: String { existing.isEmpty ? newBranch.trimmed : source?.name ?? "" }
    private var suggested: String { repo.root.lastPathComponent + "-" + name.replacingOccurrences(of: "/", with: "-") }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Picker("工作分支", selection: $existing) {
                    Text("从当前提交新建").tag("")
                    ForEach(available) { Text($0.name).tag($0.ref) }
                }.frame(maxWidth: 228)
                if existing.isEmpty { TextField("新分支名", text: $newBranch).frame(maxWidth: 200) }
                TextField(name.isEmpty ? "新文件夹名称" : suggested, text: $folder)
                Button("选择位置并创建…", action: create)
                    .disabled(name.isEmpty || repo.head == "(initial)" || rows == nil)
            }.textFieldStyle(.roundedBorder).padding(14)
            Divider()
            if let rows {
                List(rows) { row in
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Label(row.title, systemImage: "arrow.triangle.branch").fontWeight(.medium).lineLimit(1)
                                if row.main { Text("主工作树") }
                                if row.id == repo.id { Text("当前").foregroundStyle(Color.sea) }
                                if row.locked { Label("已锁定", systemImage: "lock") }
                                if row.missing { Text("目录不可用").foregroundStyle(.orange) }
                                Text(row.head.prefix(8)).monospaced().foregroundStyle(.secondary)
                            }
                            Text(row.id).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                .textSelection(.enabled).help(row.id)
                        }
                        Spacer()
                        if !row.missing {
                            if !git.repositories.contains(where: { $0.id == row.id }) {
                                Button("关联到项目") {
                                    guard row.root.inside(space.project.directory) ||
                                            confirm("关联项目外的工作树？", row.id, action: "关联") else { return }
                                    space.includeRepository(row.root)
                                }
                            }
                            Glyph("folder", "在 Finder 打开") { NSWorkspace.shared.open(row.root) }
                            Glyph("terminal", "在此工作树新建终端") {
                                guard Project.accessible(row.id) else { git.problem = "目录不可用，请刷新。"; return }
                                git.browser = nil
                                space.newTab(directory: row.root)
                            }
                        }
                        if !row.main && row.id != repo.id && !row.locked && !row.missing && !row.branch.isEmpty {
                            Button("移除…", role: .destructive) { remove(row) }
                        }
                    }.padding(.vertical, 7)
                }
            } else {
                Spacer()
                ProgressView().frame(maxWidth: .infinity)
                Spacer()
            }
            Divider()
            Text("所有工作树共享分支和提交，各自保留文件和暂存区。只允许移除干净且未锁定的其他分支工作树。")
                .foregroundStyle(.secondary).padding(12)
        }
        .disabled(git.writing)
        .task(id: browser.refresh) {
            do {
                let result = try await Git.worktrees(repo)
                try Task.checkCancellation()
                rows = result
                if !existing.isEmpty && source == nil { existing = "" }
            } catch {
                if !Task.isCancelled { rows = []; git.problem = error.localizedDescription }
            }
        }
    }

    private func create() {
        let component = folder.trimmed.isEmpty ? suggested : folder.trimmed
        guard !component.contains("/"), ![".", "..", ".git"].contains(component.lowercased()),
              !component.contains("\0"), !component.contains(where: \.isNewline) else {
            git.problem = "请填写单个新文件夹的名称。"
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = repo.root.deletingLastPathComponent()
        panel.prompt = "选择父目录"
        panel.message = "将在所选目录下创建「\(component)」"
        guard panel.runModal() == .OK, let parent = panel.url?.resolvingSymlinksInPath() else { return }
        let root = parent.appendingPathComponent(component, isDirectory: true)
        let branch = name, from = source
        let detail = "\(root.path)\n\(from == nil ? "创建新分支" : "使用本地分支") · \(branch)\n起始提交 · \((from?.tip.oid ?? repo.head).prefix(12))\n不会复制当前未提交的改动。"
        guard confirm("创建工作树？", detail, action: "创建工作树") else { return }
        browser.perform(git, repo: repo, note: "已创建 \(branch) 的工作树，可从列表关联到项目。") {
            _ = try await Git.addWorktree(repo, to: root, branch: branch, existing: from)
            folder = ""
            newBranch = ""
            existing = ""
        }
    }

    private func remove(_ row: WorktreeRow) {
        let spaces = space.workspace?.spaces ?? [space]
        guard !spaces.contains(where: { $0.usesDirectory(row.root) }) else {
            git.problem = "该目录仍是项目或终端的工作目录，请先关闭关联终端或检查项目位置。"
            return
        }
        let detail = "\(row.id)\n\(row.branch) · \(row.head.prefix(12))\n将删除此目录和其中的检出文件，保留分支。请先关闭使用该目录的外部工具。"
        guard confirm("移除工作树？", detail, action: "确认移除") else { return }
        browser.perform(git, repo: repo, note: "已移除工作树，保留分支 \(row.branch)") {
            try await Git.removeWorktree(repo, row: row)
            space.project.includedRepos.removeAll { $0 == row.id }
            git.forgetWorktree(row.id)
        }
    }
}

extension Space {
    func usesDirectory(_ directory: URL) -> Bool {
        project.directory.inside(directory) || panes.values.contains { $0.usesDirectory(directory) }
    }
}
