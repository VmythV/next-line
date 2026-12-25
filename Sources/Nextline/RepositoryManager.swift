import SwiftUI

struct RepositoryManager: View {
    let space: Space
    @ViewState private var folder: URL?
    @ViewState private var searchRequest = 0
    @ViewState private var found: [URL] = []
    @ViewState private var scanning = false
    @ViewState private var problem: String?
    private var git: GitPanelModel { space.git }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("管理仓库", systemImage: "folder.badge.gearshape").font(.headline)
                Text(space.project.name).foregroundStyle(.secondary)
                Spacer()
                if scanning || git.scanning { ProgressView().controlSize(.small) }
                Button("重新扫描") { git.start(space.project) }
                Button("深入查找…") { chooseFolder(search: true) }
                Button("添加仓库…") { chooseFolder() }
            }.padding(16)
            Divider()
            List {
                Section("已关联 · \(git.repositories.count)") {
                    ForEach(git.repositories) { repo in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(space.project.repoName(repo)).fontWeight(.medium)
                                Text(repo.id).foregroundStyle(.secondary).textSelection(.enabled).truncationMode(.middle)
                                if let error = repo.failure { Text(error).foregroundStyle(.orange).lineLimit(2).help(error) }
                            }
                            Spacer()
                            Button("重新定位…") { chooseFolder(replacing: repo) }
                            Button("解除关联") { space.ignoreRepository(repo) }
                        }.padding(.vertical, 5).help(repo.id)
                    }
                }
                if let folder {
                    Section("查找结果 · \(folder.shortPath)") {
                        let matches = found.filter { url in !git.repositories.contains { $0.id == url.path } }
                        if !scanning && matches.isEmpty { Text("没有发现其他仓库。").foregroundStyle(.secondary) }
                        ForEach(matches, id: \.path) { url in
                            HStack {
                                Text(url.shortPath).truncationMode(.middle).help(url.path)
                                Spacer()
                                Button("关联") { space.includeRepository(url) }
                            }
                        }
                    }
                }
                if !space.project.ignoredRepos.isEmpty {
                    Section("已忽略") {
                        ForEach(space.project.ignoredRepos, id: \.self) { path in
                            HStack {
                                Text(path).truncationMode(.middle).help(path)
                                Spacer()
                                Button("恢复关联") { include(URL(fileURLWithPath: path)) }
                            }
                        }
                    }
                }
            }.listStyle(.inset).lineLimit(1).buttonStyle(.bordered).controlSize(.small)
            Divider()
            HStack {
                Text(problem ?? "解除关联只会从本项目隐藏仓库，文件和 Git 记录都会保留。")
                    .foregroundStyle(problem == nil ? Color.secondary : .orange).textSelection(.enabled)
                Spacer()
                Button("完成") { git.managing = false }.keyboardShortcut(.cancelAction)
            }.padding(16)
        }.frame(width: 690, height: min(500, max(370, (space.gitWindow?.frame.height ?? 620) - 92)))
            .font(.system(size: 12)).tint(Color.sea)
            .task(id: searchRequest) {
                guard let folder else { return }
                let project = space.project
                scanning = true
                let task = Task.detached(priority: .utility) { Git.discover(project, inside: folder) }
                let urls = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
                guard !Task.isCancelled else { return }
                found = urls
                scanning = false
            }
    }

    private func chooseFolder(search: Bool = false, replacing: Repository? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = space.project.directory
        panel.prompt = search ? "深入查找" : "选择仓库"
        guard panel.runModal() == .OK, let url = panel.url?.resolvingSymlinksInPath() else { return }
        problem = nil
        if search {
            guard url.inside(space.project.directory) else { problem = "请在当前项目内选择查找目录。"; return }
            folder = url
            found = []
            searchRequest += 1
        } else { include(url, replacing: replacing) }
    }

    private func include(_ url: URL, replacing: Repository? = nil) {
        let root = url.resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path) else {
            problem = "未找到工作树，请检查目录和访问权限。"
            return
        }
        if let replacing {
            guard confirm("重新定位此仓库？", "\(replacing.id)\n→ \(root.path)\n仅修改关联。不会将原提交草稿转给其他工作树。", action: "重新定位") else { return }
        } else if !root.inside(space.project.directory),
                  !confirm("关联项目外的 Git 仓库？", root.path, action: "关联仓库") { return }
        problem = nil
        space.includeRepository(root, replacing: replacing)
    }
}
