import SwiftUI

struct CommitFiles: View {
    let target: GitCommit
    let base: GitCommit?
    @ViewState private var files = [Change]()
    @ViewState private var selection: String?
    @ViewState private var message = "正在读取文件…"

    var body: some View {
        let key = [target.id, base?.id]
        Group {
            if let file = files.first(where: { $0.path == selection }) ?? files.first {
                HSplitView {
                    List(files, selection: Binding(get: { file.id as String? }, set: { selection = $0 })) { entry in
                        HStack(spacing: 6) {
                            Text(entry.xy).monospaced().foregroundStyle(entry.xy == "A" ? Color.sea : entry.xy == "D" ? .red : .secondary)
                            Text(entry.path).lineLimit(1).truncationMode(.middle)
                        }.help((entry.original.map { $0 + " → " } ?? "") + entry.path).padding(.vertical, 3)
                    }.listStyle(.inset).accessibilityLabel("变更文件")
                        .frame(minWidth: 118, idealWidth: 160, maxWidth: 246)
                    ReadOnlyDiff { try await Git.patch(target, from: base, file: file) }
                        .id(key + [file.path])
                }
            } else {
                Text(message).foregroundStyle(.secondary).textSelection(.enabled).padding()
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: key) {
                files = []
                selection = nil
                message = "正在读取文件…"
                do {
                    let result = try await Git.files(target, from: base)
                    guard !Task.isCancelled else { return }
                    files = result
                    message = base == nil ? "此提交没有文件改动" : "两个版本的文件内容相同"
                } catch { if !Task.isCancelled { message = error.localizedDescription } }
            }
    }
}

struct ReadOnlyDiff: View {
    let read: () async throws -> Data
    @ViewState private var diff: GitDiff?
    @ViewState private var message = "正在读取差异…"

    var body: some View {
        Group {
            if let diff { DiffView(diff: diff) }
            else { Text(message).textSelection(.enabled).foregroundStyle(.secondary).padding() }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .task {
                do {
                    let data = try await read()
                    guard !Task.isCancelled else { return }
                    if data.isEmpty { message = "没有内容差异" }
                    else { diff = GitDiff(data) }
                } catch { if !Task.isCancelled { message = error.localizedDescription } }
            }
    }
}
