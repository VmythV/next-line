import SwiftUI

struct DiffView: View {
    var space: Space?
    var path = ""
    let diff: GitDiff
    var unstage = false
    var busy = false
    var apply: ((Int) -> Void)?
    @ViewState private var block = 0
    @ViewState private var compare = false

    private var canCompare: Bool {
        guard let first = diff.headers.first else { return false }
        return diff.lines[first].hasPrefix("@@ -") && !diff.lines.dropFirst().contains { $0.hasPrefix("diff --git ") }
    }
    private var split: Bool { canCompare && (space?.git.sideBySide ?? compare) }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                if space != nil || !diff.headers.isEmpty {
                    HStack(spacing: 3) {
                        if let space {
                            Glyph("chevron.left", "上一个文件", size: 11) { space.git.step(-1, in: space.project) }
                            Glyph("chevron.right", "下一个文件", size: 11) { space.git.step(1, in: space.project) }
                            Text(unstage ? "已暂存" : "工作区").font(.caption2).foregroundStyle(.secondary).fixedSize()
                            Text(path).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                                .frame(minWidth: 62, maxWidth: .infinity, alignment: .leading)
                                .help("\(space.git.activeRepo?.id ?? "")\n\(path)")
                        } else { Spacer(minLength: 0) }
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 5) {
                                options(proxy)
                                if let change = discardable { fileMenu { discard(change) }.disabled(busy) }
                            }.labelStyle(.iconOnly).controlSize(.small)
                            fileMenu {
                                options(proxy)
                                if let change = discardable {
                                    Divider()
                                    discard(change)
                                }
                            }
                        }
                    }.padding(.horizontal, 6).frame(height: 30)
                    Divider()
                }
                if diff.ignoringWhitespace {
                    HStack(spacing: 6) {
                        Text("已忽略空白 · 只读").foregroundStyle(.secondary)
                        Button("显示完整差异") { space?.git.ignoreWhitespace = false }.buttonStyle(.link)
                        Spacer(minLength: 0)
                    }.font(.caption).padding(.horizontal, 8).padding(.vertical, 4).background(Color.sea.opacity(0.06))
                }
                if diff.data.isEmpty {
                    Text(diff.ignoringWhitespace ? "忽略空白后没有差异" : "没有内容差异")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if split {
                    columns
                } else {
                    GeometryReader { bounds in rows(minWidth: bounds.size.width) }
                }
            }
        }.frame(minWidth: 200, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: diff.headers) { block = 0 }
    }

    @ViewBuilder private func options(_ proxy: ScrollViewProxy) -> some View {
        if diff.headers.count > 1 {
            Button("上一处差异", systemImage: "arrow.up") { jump(-1, proxy) }
                .disabled(block == 0).help("上一处差异")
            Text("\(min(block + 1, diff.headers.count))/\(diff.headers.count)").monospacedDigit()
            Button("下一处差异", systemImage: "arrow.down") { jump(1, proxy) }
                .disabled(block + 1 >= diff.headers.count).help("下一处差异")
        }
        if let git = space?.git, git.selectedChange?.untracked != true {
            Button(diff.ignoringWhitespace ? "含空白" : "忽略空白") { git.ignoreWhitespace.toggle() }
                .help("忽略空白时只读，显示完整差异后可按块暂存")
                .foregroundStyle(diff.ignoringWhitespace ? Color.sea : .secondary)
                .accessibilityValue(diff.ignoringWhitespace ? "开启" : "关闭")
        }
        if canCompare {
            Button(split ? "行内差异" : "左右对照", systemImage: split ? "rectangle" : "rectangle.split.2x1") {
                if let space { space.git.sideBySide.toggle() } else { compare.toggle() }
            }.help(split ? "行内差异" : "左右对照")
        }
    }

    private func fileMenu<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        Menu(content: content) { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24)
            .help("当前文件操作").accessibilityLabel("当前文件操作")
    }

    private var discardable: Change? {
        guard !unstage, let change = space?.git.selectedChange, change.canDiscard,
              change.path == path, !diff.ignoringWhitespace, !diff.data.isEmpty else { return nil }
        return change
    }

    @ViewBuilder private func discard(_ change: Change) -> some View {
        if let space, let repo = space.git.activeRepo {
            Button("丢弃未暂存改动…", role: .destructive) {
                let detail = "\(repo.id)\n\(repo.title) · \(path)\n\n将使用暂存区版本恢复这一个文件。未暂存改动无法撤销，已暂存的内容保持不变。"
                if confirm("丢弃「\(path)」的未暂存改动？", detail, action: "丢弃未暂存改动") {
                    space.git.write(repo) { try await Git.discard(repo, change: change, preview: diff) }
                }
            }.disabled(busy)
        }
    }

    private func jump(_ direction: Int, _ proxy: ScrollViewProxy) {
        let next = block + direction
        guard diff.headers.indices.contains(next) else { return }
        block = next
        proxy.scrollTo(diff.headers[next], anchor: .topLeading)
    }

    private func header(_ index: Int) -> some View {
        HStack(spacing: 9) {
            if let apply, diff.hunks.contains(index) {
                Button(unstage ? "取消暂存此块" : "暂存此块") { apply(index) }.controlSize(.small).disabled(busy)
            }
            Text(diff.lines[index]).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).foregroundStyle(.secondary)
        }.padding(.horizontal, 7).padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.sea.opacity(diff.headers.indices.contains(block) && diff.headers[block] == index ? 0.13 : 0.06))
    }

    private func code(_ index: Int?, wrap: Bool = false) -> some View {
        let raw = index.map { diff.lines[$0] } ?? ""
        let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
        return Text(line.isEmpty ? " " : line).font(.system(size: 11.5, design: .monospaced))
            .fixedSize(horizontal: !wrap, vertical: true)
            .padding(.horizontal, 7).padding(.vertical, 1.5)
            .frame(maxWidth: .infinity, maxHeight: wrap ? .infinity : nil, alignment: .topLeading)
            .background(line.first == "+" ? Color.green.opacity(0.13) : line.first == "-" ? Color.red.opacity(0.12) : .clear)
    }

    private func rows(minWidth: CGFloat) -> some View {
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach((diff.hunks.first ?? 0)..<diff.lines.endIndex, id: \.self) { i in
                    Group {
                        if diff.lines[i].hasPrefix("@@") { header(i) } else { code(i) }
                    }.frame(minWidth: minWidth, alignment: .leading).id(i)
                }
            }.textSelection(.enabled).padding(.vertical, 5)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var columns: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(space == nil ? "变更前" : unstage ? "HEAD" : "暂存区").frame(maxWidth: .infinity)
                Divider()
                Text(space == nil ? "变更后" : unstage ? "暂存区" : "工作区").frame(maxWidth: .infinity)
            }.font(.caption).foregroundStyle(.secondary).frame(height: 23)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(diff.pairedLines()) { pair in
                        if diff.lines[pair.id].hasPrefix("@@") {
                            header(pair.id)
                        } else {
                            HStack(alignment: .top, spacing: 0) {
                                code(pair.left, wrap: true)
                                Divider()
                                code(pair.right, wrap: true)
                            }.fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }.textSelection(.enabled)
            }
        }
    }
}
