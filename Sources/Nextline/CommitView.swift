import SwiftUI

struct CommitEditor: View {
    let space: Space
    let batch: GitBatch
    let row: GitBatch.Row
    @FocusState private var editing: Bool
    private var draft: Binding<String> {
        let key = row.repo.draftKey
        return Binding(get: { space.project.gitDrafts[key] ?? "" }, set: { value in
            space.project.gitDrafts[key] = value.isEmpty ? nil : value
        })
    }

    var body: some View {
        if let review = row.commit {
            let changes = review.repo.stagedChanges
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("已暂存 · \(changes.count)").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    if batch.rows.count == 1 {
                        Text("未暂存的改动会留在工作区").font(.callout).foregroundStyle(.secondary)
                    }
                }
                if !changes.isEmpty {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(changes) { change in
                                HStack(spacing: 9) {
                                    Text(String(change.xy.prefix(1))).monospaced().foregroundStyle(Color.sea)
                                    Text(change.original.map { $0 + " → " + change.path } ?? change.path)
                                        .lineLimit(1).truncationMode(.middle).help(change.path)
                                    Spacer()
                                    Glyph("minus", "取消暂存 \(change.path)", size: 11) {
                                        batch.unstage(change, in: row, git: space.git)
                                    }.disabled(space.git.busy || row.issue != nil)
                                }.padding(.horizontal, 8)
                            }
                        }
                    }
                    .frame(height: min(batch.rows.count == 1 ? 130 : 78, CGFloat(changes.count) * 26))
                    .background(Color.panel, in: RoundedRectangle(cornerRadius: 6))
                }
                HStack {
                    Text("提交信息").fontWeight(.medium)
                    Spacer()
                    if batch.rows.count > 1 {
                        let empty = batch.rows.filter { $0 !== row && (space.project.gitDrafts[$0.repo.draftKey] ?? "").isEmpty }
                        Button("填入其他空白项") {
                            for other in empty { space.project.gitDrafts[other.repo.draftKey] = draft.wrappedValue }
                        }.buttonStyle(.link).font(.callout).disabled(empty.isEmpty || draft.wrappedValue.trimmed.isEmpty)
                    }
                }.padding(.top, 2)
                TextEditor(text: draft).font(.body).focused($editing).scrollContentBackground(.hidden)
                    .padding(6).frame(height: batch.rows.count == 1 ? 85 : 52)
                    .background(Color.panel, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(editing ? Color.sea : Color.hairline))
                    .accessibilityLabel("\(row.name) 提交信息")
                    .onAppear { editing = batch.rows.first === row }
            }
        }
    }
}

struct CommitDetails: View {
    let result: CommitResult
    @Environment(\.dismiss) private var dismiss
    @ViewState private var content = "正在读取提交…"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(result.repo.root.lastPathComponent).font(.headline)
                Text(result.shortID).monospaced()
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if !result.verified {
                Text("无法确认提交内容和父提交与预览一致。请检查下方实际结果及仓库钩子，提交草稿已保留。")
                    .foregroundStyle(.secondary)
            }
            ScrollView([.horizontal, .vertical]) {
                Text(content).font(.system(.callout, design: .monospaced)).textSelection(.enabled).padding(10)
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.panel, in: RoundedRectangle(cornerRadius: 7))
        }.padding(18).frame(width: 560, height: 395)
            .task {
                do {
                    content = try await Git.text(result.repo.root, ["show", "--no-ext-diff", "--no-textconv",
                        "--no-show-signature", "--no-color", "--stat", "--patch", result.id, "--"])
                } catch { content = error.localizedDescription }
            }
    }
}
