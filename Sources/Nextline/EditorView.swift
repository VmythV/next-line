import SwiftUI

struct EditorView: View {
    @Bindable var editor: Editor
    @Bindable var space: Space
    @FocusState private var focusTitle: Bool
    @ViewState private var showSource = false

    private var entry: Entry { editor.entry }
    private var margin: CGFloat { space.canvasOpen ? 44 : 18 }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Glyph("chevron.left", "返回  Esc") {
                    if space.canvasOpen { space.toggleCanvas() } else { space.closeEditor() }
                }
                Text(space.project.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Spacer(minLength: 2)
                if editor.isIdea {
                    Button { space.toggleCanvas() } label: {
                        Label(space.canvasOpen ? "收起画布" : "展开画布",
                              systemImage: space.canvasOpen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 12, weight: .medium)).fixedSize()
                    }.buttonStyle(.plain).foregroundStyle(Color.sea).padding(.horizontal, 4)
                        .help(space.canvasOpen ? "收起画布  Esc" : "展开画布")
                }
                Button(editor.isNewTask ? "添加任务" : "完成记录") { space.closeEditor(complete: true) }
                    .buttonStyle(.borderedProminent).controlSize(.regular)
            }.padding(.horizontal, 12).frame(height: 51)
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                TextField(editor.isIdea ? "灵感标题（可选）" : "任务标题", text: editor.binding(\.title), axis: .vertical)
                    .font(.system(size: space.canvasOpen ? 26 : 20, weight: .semibold))
                    .textFieldStyle(.plain).lineLimit(1...3).focused($focusTitle)
                    .padding(.top, space.canvasOpen ? 20 : 8)
                HStack {
                    Button(editor.preview ? "编辑" : "预览") { editor.preview.toggle() }.buttonStyle(.plain)
                        .foregroundStyle(Color.sea)
                    Text("Markdown").foregroundStyle(.tertiary)
                    Spacer()
                    if let error = editor.saveError {
                        Button("保存失败，重试") { editor.flush() }.buttonStyle(.plain).foregroundStyle(.red).help(error)
                    } else {
                        Image(systemName: editor.dirty ? "arrow.triangle.2.circlepath" : "checkmark")
                        Text(editor.dirty ? "保存中" : editor.savedRevision == 0 ? "自动保存" : entry.state.isDraft ? "草稿已保存" : "已保存")
                    }
                }.font(.system(size: 11)).foregroundStyle(.secondary)
                if let error = editor.saveError {
                    Text(error).foregroundStyle(.red).font(.caption).lineLimit(3).textSelection(.enabled)
                }
                Divider()
                ZStack(alignment: .topLeading) {
                    if entry.body.isEmpty && !editor.preview {
                        Text(editor.isIdea ? "写下你的想法…" : "描述目标、限制和实现思路…")
                            .foregroundStyle(.tertiary).font(.system(size: 15)).padding(.top, 8)
                    }
                    WritingArea(text: editor.binding(\.body), focusOnOpen: !editor.isNewTask,
                                preview: editor.preview, focusRequest: space.focusInspector)
                        .opacity(editor.preview ? 0 : 1).allowsHitTesting(!editor.preview)
                    if editor.preview {
                        MarkdownPreview(source: entry.body) { line in
                            var lines = entry.body.components(separatedBy: "\n")
                            guard lines.indices.contains(line - 1),
                                  let range = lines[line - 1].range(of: #"\[[ xX]\]"#, options: .regularExpression) else { return }
                            let checked = lines[line - 1][range] == "[ ]"
                            lines[line - 1].replaceSubrange(range, with: checked ? "[x]" : "[ ]")
                            editor.binding(\.body).wrappedValue = lines.joined(separator: "\n")
                        }
                    }
                }
                if !editor.isIdea { acceptance }
            }
            .padding(.horizontal, margin).padding(.vertical, 12)
            .frame(maxWidth: space.canvasOpen ? 940 : .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 10) {
                Text("\(entry.body.count) 字").foregroundStyle(.secondary).font(.caption)
                Spacer()
                if let source = entry.source, let item = space.entries.first(where: { $0.id == source }) {
                    Button("来源") { showSource = true }
                        .popover(isPresented: $showSource) {
                            let snapshot = space.batches.first(where: { $0.id == entry.batchID })?.snapshot ?? item
                            VStack(alignment: .leading, spacing: 8) {
                                Text(snapshot.displayTitle).font(.headline)
                                ScrollView { Text(snapshot.body).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                            }.padding().frame(width: 340, height: 240)
                        }
                }
                if !editor.isNewTask && (entry.state.isOpen || [.idea, .decomposed].contains(entry.state)) {
                    Button("复制拆解提示词") { if editor.flush() { space.copyPrompt(entry) } }
                    Button("导入清单") {
                        if editor.flush() {
                            let saved = entry
                            if space.closeEditor(refocus: false) { space.openImport(saved) }
                        }
                    }
                }
            }
            .controlSize(.small).padding(.horizontal, 16).frame(height: 44)
        }
        .onAppear { if editor.isNewTask { focusTitle = true } }
    }

    private var acceptance: some View {
        VStack(spacing: 6) {
            Divider()
            HStack {
                Text("验收条件").font(.callout.weight(.medium))
                Spacer()
                Glyph("plus", "添加验收条件") {
                    editor.binding(\.acceptance).wrappedValue.append(.init(text: ""))
                }
            }
            if !entry.acceptance.isEmpty {
                ScrollView {
                    ForEach(editor.binding(\.acceptance)) { $condition in
                        HStack {
                            Toggle("", isOn: $condition.checked).labelsHidden()
                            TextField("可验证的条件", text: $condition.text, axis: .vertical).textFieldStyle(.plain)
                            Glyph("minus.circle", "移除条件", size: 12) {
                                editor.binding(\.acceptance).wrappedValue.removeAll { $0.id == condition.id }
                            }
                        }
                    }
                }.frame(maxHeight: 115)
            }
        }
    }
}
