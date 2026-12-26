import SwiftUI

struct ImportInput: View {
    @Bindable var space: Space
    let source: Entry
    @ViewState private var parsing = false
    @ViewState private var errorText = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Glyph("chevron.left", "返回  Esc") { space.cancelImport() }
                Text("导入清单").font(.headline)
                Spacer()
                Text(space.project.name).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(space.project.name)
            }.padding(.horizontal, 12).frame(height: 40)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text(source.displayTitle).font(.headline).lineLimit(2).help(source.displayTitle)
                Text("粘贴 Markdown 列表或含 tasks 的 JSON 清单。").font(.callout).foregroundStyle(.secondary)
                WritingArea(text: $space.importText, focusOnOpen: true, fontSize: 13, focusRequest: space.focusInspector)
                    .padding(.horizontal, 11).padding(.vertical, 4)
                    .overlay(alignment: .topLeading) {
                        if space.importText.isEmpty {
                            Text("- [ ] 选择导出目录\n- [ ] 生成预览").lineSpacing(5)
                                .foregroundStyle(.tertiary).padding(11).allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).stroke(Color.hairline).allowsHitTesting(false) }
                    .accessibilityLabel("拆解清单")
                    .onChange(of: space.importText) { errorText = "" }
                if !errorText.isEmpty { Text(errorText).foregroundStyle(.red).font(.callout) }
            }.padding(16)
            Divider()
            HStack {
                Text("⇧⌘I  预览").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { space.cancelImport() }
                Button(parsing ? "正在解析…" : "预览候选") { parsing = true }
                    .help("预览候选  ⇧⌘I")
                    .onChange(of: space.importShortcut) { if !space.importText.trimmed.isEmpty { parsing = true } }
                    .buttonStyle(.borderedProminent).disabled(parsing || space.importText.trimmed.isEmpty)
            }.padding(.horizontal, 16).frame(height: 44)
        }.background(Color.panel)
        .task(id: parsing) {
            guard parsing else { return }
            defer { parsing = false }
            let text = space.importText
            do {
                let items = try await Task.detached { try ImportParser.parse(text) }.value
                guard !Task.isCancelled, text == space.importText, space.importing?.source.id == source.id else { return }
                let batch = ImportBatch(snapshot: source, items: items, existing: space.entries)
                try space.saveBatch(batch)
                space.importing = nil
                space.importText = ""
                space.reviewing = batch
            } catch {
                if !Task.isCancelled, text == space.importText { errorText = error.localizedDescription }
            }
        }
    }
}

struct ReviewBatch: View {
    let space: Space
    @Binding var batch: ImportBatch
    @FocusState private var focused: Bool
    @ViewState private var errorText = ""
    @ViewState private var showOriginal = false
    @ViewState private var comparison: Entry?
    private var chosen: [Candidate] { batch.items.filter(\.selected) }
    private var source: Entry? { space.entries.first { $0.id == batch.snapshot.id } }
    private var canSubmit: Bool {
        source?.canSplit == true && !chosen.isEmpty && chosen.allSatisfy { $0.problem == nil && !$0.title.trimmed.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Glyph("chevron.left", "稍后处理  Esc") { space.saveReview(close: true) }
                Text("确认任务").font(.headline)
                Spacer()
                Text(batch.created.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
            }.padding(.horizontal, 12).frame(height: 40)
            Divider()
            HStack {
                Text(batch.snapshot.displayTitle).font(.headline).lineLimit(1)
                    .help(space.project.name + " / " + batch.snapshot.displayTitle)
                Spacer()
                Button("查看原文") { showOriginal = true }
                    .popover(isPresented: $showOriginal) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("预览时的原文").bold()
                                EntryDetails(entry: batch.snapshot)
                                if let source, source.revision != batch.snapshot.revision {
                                    Text("最新原文").bold()
                                    EntryDetails(entry: source)
                                }
                            }.textSelection(.enabled).padding()
                        }.frame(width: 360, height: 280)
                    }
            }.controlSize(.small).padding(.horizontal, 16).padding(.top, 12)
            VStack(alignment: .leading, spacing: 4) {
                if source?.canSplit != true {
                    Text("导入已暂停。请先恢复已归档的来源，或重新打开已完成的任务。").foregroundStyle(.orange)
                } else if source?.revision != batch.snapshot.revision {
                    Text("原文已修改，请核对两个版本后再确认。").foregroundStyle(.orange)
                }
                Text(batch.snapshot.state.isIdea ? "确认后，原灵感标记为已拆解。" :
                     batch.snapshot.group == nil ? "确认后，原任务转为任务组。" : "确认后，新任务将替换组内的原任务。")
                    .foregroundStyle(.secondary)
            }
            .font(.callout).padding(.horizontal, 16).padding(.top, 6)
            HStack {
                Button("全选") {
                    for i in batch.items.indices {
                        batch.items[i].selected = batch.items[i].problem == nil && !batch.items[i].title.trimmed.isEmpty
                    }
                }
                Button("全不选") { for i in batch.items.indices { batch.items[i].selected = false } }
                Spacer()
                Text("已选 \(chosen.count) / \(batch.items.count)").font(.callout).foregroundStyle(.secondary)
            }.controlSize(.small).padding(.horizontal, 16).padding(.vertical, 10).disabled(batch.items.isEmpty)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach($batch.items) { $item in
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                Toggle("加入待办", isOn: $item.selected).labelsHidden()
                                    .accessibilityLabel("加入待办，\(item.title)")
                                TextField("任务标题", text: $item.title, axis: .vertical).font(.headline)
                                Menu {
                                    Button("向上移动") { shift(item, by: -1) }
                                    Button("向下移动") { shift(item, by: 1) }
                                    Button("移除") { batch.items.removeAll { $0.id == item.id } }
                                } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 22)
                                    .accessibilityLabel("调整顺序或移除")
                            }
                            if let issue = item.problem {
                                Text(issue).foregroundStyle(.red).font(.caption)
                                Button("已核对并修正") { item.problem = nil }.controlSize(.small).disabled(item.title.trimmed.isEmpty)
                            } else if item.title.trimmed.isEmpty { Text("标题不能为空").foregroundStyle(.red) }
                            else if let other = duplicate(item) {
                                Button("已有同名任务，查看原任务") { comparison = other }
                                    .buttonStyle(.plain).foregroundStyle(Color.sea).font(.callout)
                            } else if batch.items.contains(where: { $0.id != item.id && $0.title.matchingTitle == item.title.matchingTitle }) {
                                Text("同批标题重复，勾选后仍会创建。").foregroundStyle(.orange).font(.caption)
                            }
                            CandidateDescription(bodyText: $item.body)
                            TextField("验收条件，每行一条", text: Binding(get: { item.acceptance.joined(separator: "\n") },
                                                                set: { item.acceptance = $0.components(separatedBy: "\n") }),
                                      axis: .vertical).lineLimit(1...6)
                        }.textFieldStyle(.plain).padding(.horizontal, 16).padding(.vertical, 12)
                        .background(item.selected ? Color.sea.opacity(0.06) : .clear)
                        .overlay(alignment: .bottom) { Color.hairline.frame(height: 1) }
                        .onChange(of: item.title) {
                            if item.title.trimmed.isEmpty || duplicate(item) != nil ||
                                batch.items.contains(where: { $0.id != item.id && $0.title.matchingTitle == item.title.matchingTitle }) {
                                item.selected = false
                            }
                        }
                    }
                }
            }
            .overlay {
                if batch.items.isEmpty {
                    EmptyState(symbol: "checklist", title: "已移除全部候选", detail: "放弃这批候选后，可以重新导入清单。") {}
                }
            }
            .popover(item: $comparison) { other in
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("同名任务 · \(other.state.rawValue)").foregroundStyle(.secondary)
                        Spacer()
                        Button("编辑原任务") {
                            comparison = nil
                            space.edit(other, from: .review(batch.id))
                        }.controlSize(.small)
                    }
                    Divider()
                    ScrollView { EntryDetails(entry: other) }
                }.padding().frame(width: 320, height: 216)
            }
            if !errorText.isEmpty { Text(errorText).foregroundStyle(.red).font(.callout).padding(10) }
            Divider()
            HStack {
                Button("放弃") {
                    guard confirm("放弃这批候选？", "原始记录不会改变。", action: "放弃") else { return }
                    do {
                        try space.store.abandon(batch)
                        space.batches.removeAll { $0.id == batch.id }
                        space.reviewing = nil
                    } catch { errorText = error.localizedDescription }
                }
                Spacer()
                Button("稍后处理") { space.saveReview(close: true) }
                Button("加入 \(chosen.count) 条待办", action: submit).buttonStyle(.borderedProminent)
                    .onChange(of: space.importShortcut) { if canSubmit && comparison == nil && !showOriginal { submit() } }
                    .help("确认加入所选待办  ⇧⌘↩")
                    .disabled(!canSubmit)
            }.controlSize(.small).padding(.horizontal, 12).frame(height: 44)
        }.background(Color.panel)
            .focusable().focused($focused).focusEffectDisabled()
            .onAppear { focused = true }
            .onChange(of: space.focusInspector) { focused = true }
    }

    private func submit() {
        do { try space.importTasks(batch) }
        catch { errorText = error.localizedDescription }
    }

    private func duplicate(_ item: Candidate) -> Entry? {
        let title = item.title.matchingTitle
        return space.entries.first { !$0.archived && [.todo, .doing, .done].contains($0.state) &&
            $0.id != batch.snapshot.id && $0.title.matchingTitle == title }
    }

    private func shift(_ item: Candidate, by offset: Int) {
        guard let index = batch.items.firstIndex(where: { $0.id == item.id }),
              batch.items.indices.contains(index + offset) else { return }
        batch.items.swapAt(index, index + offset)
    }
}

private struct CandidateDescription: View {
    @Binding var bodyText: String
    @ViewState private var expanded = false
    @ViewState private var preview = false

    var body: some View {
        HStack {
            Button {
                expanded.toggle()
            } label: {
                Label(expanded ? "收起描述" : bodyText.isEmpty ? "添加 Markdown 描述" : "编辑描述",
                      systemImage: expanded ? "chevron.up" : "square.and.pencil")
            }
            Spacer()
            if expanded { Button(preview ? "编辑" : "预览") { preview.toggle() } }
        }.font(.caption).buttonStyle(.plain).foregroundStyle(Color.sea)
        if expanded {
            MarkdownField(text: $bodyText, preview: preview, focusOnOpen: true, fontSize: 13)
                .frame(height: 132).padding(6)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6))
        } else if !bodyText.isEmpty {
            Text(bodyText).lineLimit(3).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }
}
