import SwiftUI

struct ConflictView: View {
    let conflict: GitConflict
    let browser: GitBrowser
    let git: GitPanelModel
    @ViewState private var text: String
    @ViewState private var selected = 0
    @ViewState private var wholeFile = false

    init(conflict: GitConflict, browser: GitBrowser, git: GitPanelModel) {
        self.conflict = conflict
        self.browser = browser
        self.git = git
        _text = ViewState(initialValue: conflict.initial)
    }

    private var edited: Bool { !text.utf8.elementsEqual(conflict.original) }

    var body: some View {
        let repo = conflict.session.repo
        let scan = ConflictBlock.scan(text, width: conflict.width)
        let index = min(selected, max(0, scan.blocks.count - 1))
        let block = !wholeFile && !scan.blocks.isEmpty ? scan.blocks[index] : nil
        let highlight = block.map { NSRange($0.range, in: text) } ?? NSRange(location: 0, length: 0)
        let context = block.map { selected in
            let start = index == 0 ? text.startIndex : scan.blocks[index - 1].range.upperBound
            let end = index + 1 == scan.blocks.count ? text.endIndex : scan.blocks[index + 1].range.lowerBound
            let before = text[start..<selected.range.lowerBound].suffix(400).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            let after = text[selected.range.upperBound..<end].prefix(400).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            return (before.dropLast().suffix(2).joined(separator: "\n"), after.prefix(2).joined(separator: "\n"))
        }
        VStack(spacing: 0) {
            HStack {
                Label(conflict.file.path, systemImage: "doc.text").font(.headline).truncationMode(.middle)
                Spacer()
                Text(repo.root.shortPath).foregroundStyle(.secondary).truncationMode(.middle)
            }.lineLimit(1).padding(.horizontal, 16).frame(height: 40)
            Divider()
            HStack(spacing: 9) {
                if scan.blocks.isEmpty {
                    Text(scan.markers ? "请手动处理剩余标记" : "请核对下方结果").foregroundStyle(.secondary)
                } else {
                    Glyph("chevron.left", "上一处冲突") { selected = index - 1 }.disabled(index == 0)
                    Text("待解决 \(index + 1) / \(scan.blocks.count)").monospacedDigit()
                    Glyph("chevron.right", "下一处冲突") { selected = index + 1 }.disabled(index + 1 == scan.blocks.count)
                    Toggle("查看全文", isOn: $wholeFile).toggleStyle(.checkbox)
                }
                Spacer()
                if let block {
                    Button("采用当前") { accept(block.local, at: block.range) }
                    Button("采用来源") { accept(block.incoming, at: block.range) }
                    Button("保留双方") { accept(block.local + block.incoming, at: block.range) }
                }
            }.controlSize(.small).padding(.horizontal, 14).frame(height: 40)
            Divider()
            GeometryReader { bounds in
                HStack(spacing: 0) {
                    version(block != nil && block?.base == nil ? "基准 · 全文" : "基准", block?.base ?? conflict.base,
                            color: .secondary, context: block?.base == nil ? nil : context)
                    Divider()
                    version(conflict.session.rebase == nil ? "当前 · \(repo.title)" : "当前 · 已重放的版本",
                            block?.local ?? conflict.local, color: .sea, context: context)
                    Divider()
                    version(conflict.session.rebase == nil ? "来源 · \(conflict.session.source.map { String($0.prefix(8)) } ?? "传入改动")" : "来源 · 正在重放的提交",
                            block?.incoming ?? conflict.incoming, color: .blue, context: context)
                }.frame(height: bounds.size.height * 0.41)
                VStack(spacing: 0) {
                    Divider()
                    HStack {
                        Text("合并结果").fontWeight(.semibold)
                        Text("可直接编辑全文").foregroundStyle(.secondary)
                        Spacer()
                        Button("还原原文") {
                            if confirm("放弃本次编辑？", "恢复打开编辑器时的内容，磁盘文件保持不变。", action: "还原原文") {
                                text = conflict.initial
                                selected = 0
                            }
                        }.buttonStyle(.link).disabled(!edited)
                    }.padding(.horizontal, 14).frame(height: 32)
                    WritingArea(text: $text, focusOnOpen: false, fontSize: 12, conflictRange: highlight)
                        .padding(.horizontal, 12).background(Color.panel)
                }.frame(height: bounds.size.height * 0.59).offset(y: bounds.size.height * 0.41)
            }
            Divider()
            HStack {
                if let issue = git.problem {
                    Text(issue).foregroundStyle(.orange).lineLimit(2).help(issue).textSelection(.enabled)
                } else {
                    Text(scan.markers ? "移除全部冲突标记后才能标记解决。" : "标记解决会写入结果并暂存当前文件。")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if git.writing { ProgressView().controlSize(.small) }
                Button("取消") {
                    if !edited || confirm("放弃本次冲突编辑？", "已选内容和尚未写入的手动修改将丢失，磁盘上的冲突仍会保留。", action: "放弃编辑") {
                        browser.sync.editing = nil
                    }
                }.keyboardShortcut(.cancelAction)
                Button("标记解决") { browser.sync.resolve(conflict, result: text, browser: browser, git: git) }
                    .buttonStyle(.borderedProminent).disabled(scan.markers)
            }.padding(.horizontal, 15).frame(height: 51)
        }.font(.system(size: 12)).tint(Color.sea).disabled(git.writing)
            .interactiveDismissDisabled(edited || git.writing)
    }

    private func accept(_ replacement: String, at range: Range<String.Index>) {
        text.replaceSubrange(range, with: replacement)
        selected = min(selected, max(0, ConflictBlock.scan(text, width: conflict.width).blocks.count - 1))
    }

    private func version(_ title: String, _ content: String, color: Color, context: (String, String)?) -> some View {
        VStack(spacing: 0) {
            Text(title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                .foregroundStyle(color).background(color.opacity(0.09))
            ScrollView([.horizontal, .vertical]) {
                VStack(alignment: .leading, spacing: 4) {
                    if let context, !context.0.isEmpty { Text(context.0).foregroundStyle(.secondary) }
                    let body = content.last?.isNewline == true ? String(content.dropLast()) : content
                    Text(body.isEmpty ? "（空）" : body).padding(.vertical, 2)
                        .background(context == nil ? .clear : color.opacity(0.12))
                    if let context, !context.1.isEmpty { Text(context.1).foregroundStyle(.secondary) }
                }.font(.system(size: 12, design: .monospaced)).textSelection(.enabled).fixedSize().padding(10)
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(Color.panel)
        }.frame(maxWidth: .infinity)
    }
}
