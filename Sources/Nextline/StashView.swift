import SwiftUI

struct StashView: View {
    let git: GitPanelModel
    let browser: GitBrowser
    let repo: Repository
    @ViewState private var message = ""
    @ViewState private var includeUntracked = false
    @ViewState private var records: [GitStash]?
    @ViewState private var selected: String?

    var body: some View {
        let untracked = repo.changes.filter(\.untracked).count
        let count = repo.changes.count - (includeUntracked ? 0 : untracked)
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                TextField("搁置说明", text: $message).textFieldStyle(.roundedBorder)
                Toggle("包含未跟踪文件 · \(untracked)", isOn: $includeUntracked).toggleStyle(.checkbox)
                Button("搁置 \(count) 项") {
                    let description = message
                    let include = includeUntracked
                    browser.perform(git, repo: repo, note: "已搁置 \(count) 项改动") {
                        try await Git.stash(repo, message: description, includeUntracked: include)
                        selected = nil
                        message = ""
                        includeUntracked = false
                    }
                }.buttonStyle(.borderedProminent).disabled(count == 0 || message.trimmed.isEmpty)
            }.disabled(git.writing).padding(14)
            Divider()
            if let records {
                if let current = records.first(where: { $0.id == selected }) ?? records.first {
                    HStack(spacing: 0) {
                        List(records, selection: Binding(get: { current.id as String? }, set: { selected = $0 })) { item in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(item.selector).monospaced()
                                    Spacer()
                                    Text(item.commit.date, format: .dateTime.month().day().hour().minute())
                                }.foregroundStyle(.secondary).font(.caption)
                                Text(item.commit.subject).lineLimit(2).help(item.commit.subject)
                            }.padding(.vertical, 5)
                        }.listStyle(.inset).frame(width: 264).accessibilityLabel("搁置列表")
                        Divider()
                        VStack(spacing: 0) {
                            HStack {
                                Text(current.selector).monospaced().fontWeight(.semibold)
                                Text(current.commit.shortID).foregroundStyle(.secondary).monospaced()
                                Spacer()
                                Button("删除…", role: .destructive) {
                                    let detail = "\(repo.id)\n\(current.commit.subject)\n删除后无法从列表中恢复。"
                                    if confirm("删除 \(current.selector)？", detail, action: "删除搁置") {
                                        browser.perform(git, repo: repo, note: "已删除所选搁置") {
                                            try await Git.dropStash(repo, current)
                                        }
                                    }
                                }
                                Button("应用并保留") {
                                    browser.perform(git, repo: repo, note: "已应用到 \(repo.title)，原搁置已保留") {
                                        try await Git.applyStash(repo, current)
                                    }
                                }.buttonStyle(.borderedProminent)
                            }.disabled(git.writing).padding(14)
                            Divider()
                            ReadOnlyDiff { try await Git.stashDiff(current) }.id(current.id)
                        }
                    }
                } else {
                    Text("此仓库还没有搁置记录").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.task(id: browser.refresh) {
            do {
                let result = try await Git.stashes(repo)
                if !Task.isCancelled { records = result }
            } catch {
                if !Task.isCancelled { records = []; git.problem = error.localizedDescription }
            }
        }
    }
}
