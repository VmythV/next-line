import SwiftUI

struct EditorView: View {
    @Bindable var editor: Editor
    @Bindable var space: Space
    @FocusState private var focusTitle: Bool
    @ViewState private var showSource = false
    @ViewState private var showRelated = false
    @ViewState private var organizing = false
    @ViewState private var history: TaskGitLink?

    private var entry: Entry { editor.entry }
    private var margin: CGFloat { space.canvasOpen ? 44 : 18 }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                if case .review = editor.origin {
                    Button("返回确认任务", systemImage: "chevron.left") { space.closeEditor() }
                        .buttonStyle(.plain).help("返回确认任务  Esc")
                } else {
                    Glyph("chevron.left", space.canvasOpen ? "收起画布  Esc" : "返回\(space.overviewOrigin?.mode.rawValue ?? "")  Esc") {
                        if space.canvasOpen { space.toggleCanvas() } else { space.closeEditor() }
                    }
                    Text(space.project.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        .truncationMode(.middle).help(space.project.name)
                }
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
                    .help(editor.isNewTask ? "添加任务  ⌘↩" : "完成记录  ⌘↩")
            }.padding(.horizontal, 12).frame(height: 40)
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                TextField(editor.isIdea ? "灵感标题（可选）" : "任务标题", text: editor.binding(\.title), axis: .vertical)
                    .font(.system(size: space.canvasOpen ? 26 : 20, weight: .semibold))
                    .textFieldStyle(.plain).lineLimit(1...3).focused($focusTitle)
                    .padding(.top, space.canvasOpen ? 20 : 8)
                HStack {
                    Button(editor.preview ? "编辑" : "预览") { editor.preview.toggle() }.buttonStyle(.plain)
                        .foregroundStyle(Color.sea)
                    Button { organizing = true } label: {
                        Label(editor.isIdea ? "标签" : "任务计划", systemImage: "tag")
                    }.buttonStyle(.plain).foregroundStyle(Color.sea)
                        .popover(isPresented: $organizing) {
                            PlanningForm(entry) { editor.organize(priority: $0, tags: $1, today: $2) }
                        }
                    if !editor.isIdea {
                        Button { editor.linkingGit = true } label: {
                            Label(entry.gitLinks.map { "Git \($0.count)" } ?? "Git", systemImage: "link")
                        }.buttonStyle(.plain).foregroundStyle(Color.sea).help("关联 Git 分支和提交")
                    }
                    Spacer()
                    if let error = editor.saveError {
                        Button("保存失败，重试") { editor.flush() }.buttonStyle(.plain).foregroundStyle(.red).help(error)
                    } else {
                        Image(systemName: editor.dirty ? "arrow.triangle.2.circlepath" : "checkmark")
                        Text(editor.dirty ? "保存中" : editor.savedRevision == 0 ? "自动保存" : entry.state.isDraft ? "草稿已保存" : "已保存")
                    }
                }.font(.system(size: 11)).foregroundStyle(.secondary)
                EntryBadges(entry: entry)
                if let error = editor.saveError {
                    Text(error).foregroundStyle(.red).font(.caption).lineLimit(3).textSelection(.enabled)
                }
                Divider()
                ZStack(alignment: .topLeading) {
                    if entry.body.isEmpty && !editor.preview {
                        Text(editor.isIdea ? "写下你的想法…" : "描述目标、限制和实现思路…")
                            .foregroundStyle(.tertiary).font(.system(size: 15)).padding(.top, 8)
                    }
                    MarkdownField(text: editor.binding(\.body), preview: editor.preview,
                                  focusOnOpen: !editor.isNewTask, focusRequest: space.focusInspector)
                }
                if !editor.isIdea { acceptance }
            }
            .padding(.horizontal, margin).padding(.vertical, 12)
            .frame(maxWidth: space.canvasOpen ? 940 : .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 10) {
                Text("\(entry.body.count) 字").foregroundStyle(.secondary).font(.caption).lineLimit(1)
                Spacer(minLength: 0)
                if entry.state == .decomposed {
                    Button("关联任务") { showRelated = true }
                        .sheet(isPresented: $showRelated) { RelatedTasks(space: space, item: entry) }
                }
                if entry.source != nil {
                    Button("来源") { showSource = true }
                        .popover(isPresented: $showSource) {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text(entry.batchID == nil ? "灵感直转" : "拆解来源").font(.headline)
                                    if let batch = space.batches.first(where: { $0.id == entry.batchID }) {
                                        BatchDetails(batch: batch)
                                    }
                                    ForEach(space.sources(of: entry)) { snapshot in
                                        Divider()
                                        EntryDetails(entry: snapshot)
                                        if let current = space.entries.first(where: { $0.id == snapshot.id }),
                                           current.searchable != snapshot.searchable {
                                            DisclosureGroup("最新版本") { EntryDetails(entry: current) }
                                        }
                                    }
                                }.padding()
                            }.frame(width: 360, height: 320)
                        }
                }
                if !entry.archived && (entry.state == .draft || entry.state == .idea) {
                    Button("转为任务") { space.convertToTask(entry) }
                        .disabled(!entry.hasContent).help("保留原灵感，并将当前内容加入待办")
                }
                if entry.canSplit {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { splitActions }.fixedSize()
                        Menu("拆解") { splitActions }.fixedSize()
                    }
                }
            }
            .controlSize(.small).padding(.horizontal, 16).frame(height: 44)
            .onChange(of: space.importShortcut) { if entry.canSplit { space.openImport(entry) } }
        }
        .onAppear { if editor.isNewTask { focusTitle = true } }
        .sheet(isPresented: $editor.linkingGit, onDismiss: {
            if let link = history {
                history = nil
                Task { await space.viewLink(link) }
            }
        }) { TaskGitLinks(space: space, editor: editor, destination: $history) }
    }

    @ViewBuilder private var splitActions: some View {
        Button("复制拆解提示词") { space.copyPrompt(entry) }
        Button("导入清单") { space.openImport(entry) }.help("导入清单  ⇧⌘I")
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
