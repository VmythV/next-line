import SwiftUI

struct ImportInput: View {
    @Bindable var space: Space
    let source: Entry
    @ViewState private var parsing = false
    @ViewState private var errorText = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Glyph("chevron.left", "返回") { space.cancelImport() }
                Text("导入拆解结果").font(.headline)
            }
            Text("\(space.project.name)  /  \(source.displayTitle)").foregroundStyle(.secondary).lineLimit(1)
            Text("粘贴 Markdown 列表或包含 tasks 的 JSON 清单。").font(.callout)
            WritingArea(text: $space.importText, focusOnOpen: true, fontSize: 13)
                .padding(10).background(Color.panel, in: RoundedRectangle(cornerRadius: 9))
            if !errorText.isEmpty { Text(errorText).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { space.cancelImport() }
                Button(parsing ? "正在解析…" : "预览候选") { parsing = true }
                    .buttonStyle(.borderedProminent).disabled(parsing || space.importText.trimmed.isEmpty)
            }
        }.padding(16)
        .task(id: parsing) {
            guard parsing else { return }
            defer { parsing = false }
            let text = space.importText
            do {
                let items = try await Task.detached { try ImportParser.parse(text) }.value
                guard !Task.isCancelled, text == space.importText, space.importing?.id == source.id else { return }
                let batch = ImportBatch(snapshot: source, items: items, existing: space.entries)
                try space.saveBatch(batch)
                space.importing = nil
                space.importText = ""
                space.reviewing = batch
            } catch { errorText = error.localizedDescription }
        }
    }
}

struct ReviewBatch: View {
    let space: Space
    @Binding var batch: ImportBatch
    @ViewState private var errorText = ""
    @ViewState private var showOriginal = false
    private var chosen: [Candidate] { batch.items.filter(\.selected) }
    private var source: Entry? { space.entries.first { $0.id == batch.snapshot.id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Glyph("chevron.left", "稍后处理  Esc") { space.saveReview(close: true) }
                Text("确认任务").font(.headline)
                Spacer()
                Text(batch.created.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text(space.project.name + "  /  " + batch.snapshot.displayTitle).lineLimit(1)
                Spacer()
                Button("查看原文") { showOriginal = true }
                    .popover(isPresented: $showOriginal) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("预览时的原文").bold()
                                Text(batch.snapshot.displayTitle).font(.headline)
                                Text(batch.snapshot.body)
                                if let source, source.revision != batch.snapshot.revision {
                                    Text("最新原文").bold()
                                    Text(source.displayTitle).font(.headline)
                                    Text(source.body)
                                }
                            }.textSelection(.enabled).padding()
                        }.frame(width: 360, height: 280)
                    }
            }.foregroundStyle(.secondary)
            if source?.revision != batch.snapshot.revision { Text("原文已修改，请先核对两个版本。").foregroundStyle(.orange) }
            Text(batch.snapshot.state.isIdea ? "确认后，原灵感标记为已拆解。" :
                 batch.snapshot.group == nil ? "确认后，原任务转为任务组。" : "确认后，新任务将替换组内的原任务。")
                .font(.callout)
            HStack {
                Button("全选") { for i in batch.items.indices { batch.items[i].selected = true } }
                Button("全不选") { for i in batch.items.indices { batch.items[i].selected = false } }
                Spacer()
                Text("已选 \(chosen.count) · 未选 \(batch.items.count - chosen.count)").foregroundStyle(.secondary)
            }.controlSize(.small)
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach($batch.items) { $item in
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                Toggle("加入待办", isOn: $item.selected).labelsHidden()
                                TextField("任务标题", text: $item.title, axis: .vertical).font(.headline)
                                Menu {
                                    Button("向上移动") { shift(item, by: -1) }
                                    Button("向下移动") { shift(item, by: 1) }
                                    Button("移除") { batch.items.removeAll { $0.id == item.id } }
                                } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 22)
                            }
                            if item.title.trimmed.isEmpty { Text(item.problem ?? "标题不能为空").foregroundStyle(.red) }
                            else if let other = duplicate(item) {
                                Button("已有同名任务，查看原任务") {
                                    if space.saveReview(close: true) { space.edit(other) }
                                }.buttonStyle(.plain).foregroundStyle(.orange).font(.caption)
                            } else if batch.items.contains(where: { $0.id != item.id && $0.title.matchingTitle == item.title.matchingTitle }) {
                                Text("同批标题重复，勾选后仍会创建。").foregroundStyle(.orange).font(.caption)
                            }
                            TextField("任务描述", text: $item.body, axis: .vertical).lineLimit(1...4)
                            TextField("验收条件，每行一条", text: Binding(get: { item.acceptance.joined(separator: "\n") },
                                                                set: { item.acceptance = $0.components(separatedBy: "\n") }),
                                      axis: .vertical).lineLimit(1...6)
                        }.textFieldStyle(.plain).padding(13).background(Color.panel, in: RoundedRectangle(cornerRadius: 9))
                    }
                }
            }
            if !errorText.isEmpty { Text(errorText).foregroundStyle(.red) }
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
                Button("加入 \(chosen.count) 条待办") {
                    do { try space.importTasks(batch) }
                    catch { errorText = error.localizedDescription }
                }.buttonStyle(.borderedProminent).disabled(chosen.isEmpty || chosen.contains { $0.title.trimmed.isEmpty })
            }.controlSize(.small)
        }.padding(14)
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
