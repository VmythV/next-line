import SwiftUI

struct GitFileList: View {
    let space: Space
    let sections: [GitListing]
    let focusList: () -> Void
    private var git: GitPanelModel { space.git }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(sections) { section in
                        if !section.files.isEmpty {
                            if git.repositories.count > 1 {
                                HStack {
                                    Image(systemName: "folder")
                                    Text(space.project.repoName(section.repo)).fontWeight(.semibold)
                                    Spacer()
                                    Text("\(section.files.count)").monospacedDigit().foregroundStyle(.secondary)
                                }.padding(.horizontal, 6).padding(.top, 8).lineLimit(1).help(section.id)
                            }
                            let rows = section.rows
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                if index == 0 || rows[index - 1].group != row.group {
                                    Text(row.group).font(.caption).foregroundStyle(.secondary)
                                        .padding(.leading, 6).padding(.top, 6)
                                }
                                fileRow(row).id(row.id)
                            }
                        }
                    }
                }.padding(.horizontal, 6).padding(.bottom, 8)
            }.onChange(of: git.selectedRowID, initial: true) {
                if let id = git.selectedRowID { proxy.scrollTo(id) }
            }
        }.overlay {
            if sections.allSatisfy({ $0.files.isEmpty }) {
                Text("没有匹配的改动").foregroundStyle(.secondary)
            }
        }
    }

    private func fileRow(_ row: GitFileRow) -> some View {
        let repo = row.repo, file = row.file, staged = row.staged
        return HStack(spacing: 5) {
            if !staged && file.canStage {
                Toggle("选择 \(file.path)", isOn: Binding(get: {
                    git.activeRepo?.id == repo.id && git.marked.contains(file.path)
                }, set: { selected in
                    if git.activeRepo?.id != repo.id { git.choose(repo) }
                    if selected { git.marked.insert(file.path) } else { git.marked.remove(file.path) }
                })).toggleStyle(.checkbox).labelsHidden().controlSize(.small).disabled(git.busy)
            } else {
                Image(systemName: file.conflict ? "exclamationmark.triangle" : file.submodule.hasPrefix("S") ? "shippingbox" : "doc")
                    .foregroundStyle(file.conflict ? Color.orange : .secondary)
            }
            Button {
                git.show(repo, file, staged: staged)
                if file.conflict { git.openBrowser(.sync) } else { focusList() }
            } label: {
                Text(file.path).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).help(repo.id + "\n" + file.path)
                .simultaneousGesture(TapGesture(count: 2).onEnded {
                    if !file.conflict { git.enlarged.toggle() }
                })
            if staged || file.canStage {
                Glyph(staged ? "minus" : "plus", (staged ? "取消暂存 " : "暂存 ") + file.path, size: 11) {
                    if git.activeRepo?.id != repo.id { git.choose(repo) }
                    git.changeFiles(repo, [file], unstage: staged)
                }.disabled(git.busy)
            }
        }.padding(.leading, 6)
            .background(git.selectedRowID == row.id ? Color.sea.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contextMenu {
                Button("复制相对路径") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(file.path, forType: .string)
                }
                Button("在 Finder 中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([repo.root.appendingPathComponent(file.path)])
                }
            }
    }
}
