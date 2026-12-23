import SwiftUI

struct Notebook: View {
    @Bindable var space: Space
    @FocusState private var searching: Bool
    @ViewState private var collapsed = Set<Entry.State>()
    @ViewState private var group: Entry?
    private var ideas: Bool { space.project.page == .ideas }
    private var states: [Entry.State] { ideas ? [.draft, .idea, .decomposed] : [.taskDraft, .doing, .todo, .done, .group] }

    private func rows(_ state: Entry.State) -> [Entry] {
        guard space.filter == nil || space.filter == state else { return [] }
        return space.entries.filter { entry in
            entry.state == state && entry.archived == space.showArchived
               && (!entry.state.isDraft || entry.hasContent)
               && (space.resultIDs?.contains(entry.id) ?? true)
               && (space.query.isEmpty || entry.searchable.localizedCaseInsensitiveContains(space.query))
        }.sorted {
            switch state {
            case .todo: return $0.rank < $1.rank
            case .doing: return ($0.started ?? $0.created) > ($1.started ?? $1.created)
            case .done: return ($0.completed ?? $0.updated) > ($1.completed ?? $1.updated)
            default: return $0.updated > $1.updated
            }
        }
    }

    @ViewBuilder var body: some View {
        if let source = space.importing {
            ImportInput(space: space, source: source).id(source.id)
        } else if let batch = space.reviewing {
            // SwiftUI reads outgoing rows once more after switching projects or confirming.
            ReviewBatch(space: space, batch: Binding(get: {
                guard let live = space.reviewing, live.id == batch.id else { return batch }
                return live
            }, set: { if space.reviewing?.id == batch.id { space.reviewing = $0 } }))
                .id(batch.id)
        } else {
            list
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            HStack(spacing: 19) {
                page(.tasks, icon: "checkmark.circle")
                page(.ideas, icon: "lightbulb")
                Spacer(minLength: 0)
                Menu {
                    Button("全部") { space.filter = nil; space.showArchived = false }
                    ForEach(states, id: \.self) { state in
                        Button(state.rawValue) { space.filter = state; space.showArchived = false }
                    }
                    Divider()
                    Button("已归档") { space.filter = nil; space.showArchived = true }
                } label: { Image(systemName: "line.3.horizontal.decrease").frame(width: 24) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 25).help("筛选与归档")
                Glyph("plus", ideas ? "新建灵感  ⌘N" : "新建任务  ⇧⌘N") { space.begin(ideas ? .draft : .todo) }
            }
            .padding(.leading, 18).padding(.trailing, 12).frame(height: 47)
            Divider()
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(ideas ? "搜索灵感" : "搜索任务", text: $space.query).textFieldStyle(.plain).focused($searching)
                if !space.query.isEmpty { Glyph("xmark.circle.fill", "清空搜索", size: 12) { space.query = "" } }
            }
            .font(.system(size: 12)).padding(.horizontal, 9).frame(height: 31)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
            .padding(.horizontal, 15).padding(.top, 14)
            if space.showArchived || space.filter != nil || space.resultIDs != nil {
                HStack {
                    Text(space.showArchived ? "已归档" : space.filter?.rawValue ?? "本次导入")
                    Spacer()
                    Button("清除筛选") { space.switchPage(space.project.page) }.buttonStyle(.plain).foregroundStyle(Color.sea)
                }.font(.caption).padding(.horizontal, 17).padding(.top, 10)
            }
            ForEach(space.batches.filter { $0.result == nil }) { batch in
                Button { space.reviewing = batch } label: {
                    Label("\(batch.snapshot.displayTitle) · \(batch.items.count) 条待确认", systemImage: "tray.and.arrow.down")
                        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(9)
                        .background(Color.sea.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                }.buttonStyle(.plain).foregroundStyle(Color.sea).padding(.horizontal, 15).padding(.top, 10)
            }
            if states.allSatisfy({ rows($0).isEmpty }) {
                empty
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(states, id: \.self) { state in
                            let list = rows(state)
                            if !list.isEmpty {
                                section(state, count: list.count)
                                if !collapsed.contains(state) {
                                    ForEach(list) { item in noteRow(item) }
                                }
                            }
                        }
                    }.padding(.horizontal, 15).padding(.bottom, 22)
                }
            }
            Divider()
            HStack(spacing: 7) {
                Image(systemName: "internaldrive").imageScale(.small)
                Text("本机存储")
                Spacer()
                Text(ideas ? "⌘N  记录灵感" : "⇧⌘N  新建任务")
            }
            .font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 16).frame(height: 36)
        }
        .background(Color.panel)
        .onChange(of: space.focusInspector) { searching = true }
        .sheet(item: $group) { item in
            VStack(alignment: .leading, spacing: 12) {
                Text(item.displayTitle).font(.title3.bold())
                Text(item.body).lineLimit(5).foregroundStyle(.secondary)
                Divider()
                ScrollView {
                    ForEach(related(item)) { child in
                        HStack { Text(child.displayTitle); Spacer(); Text(child.state.rawValue).foregroundStyle(.secondary) }
                    }
                }
                Button("关闭") { group = nil }.keyboardShortcut(.cancelAction)
            }.padding(22).frame(width: 420, height: 340)
        }
    }

    private func page(_ page: Project.Page, icon: String) -> some View {
        let selected = page == space.project.page
        return Button { space.switchPage(page) } label: {
            Label(page.rawValue, systemImage: icon).font(.system(size: 13, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.sea : .secondary).frame(height: 47)
                .overlay(alignment: .bottom) { if selected { Color.sea.frame(height: 2) } }
        }.buttonStyle(.plain)
    }

    private var empty: some View {
        let filtered = !space.query.isEmpty || space.filter != nil || space.showArchived
        return VStack(spacing: 10) {
            Spacer()
            Image(systemName: filtered ? "magnifyingglass" : ideas ? "lightbulb" : "checklist")
                .font(.system(size: 29, weight: .regular)).foregroundStyle(Color.sea)
                .frame(width: 58, height: 58).background(Color.sea.opacity(0.085), in: RoundedRectangle(cornerRadius: 17))
            Text(filtered ? "没有匹配的记录" : ideas ? "记下第一个灵感" : "还没有任务").font(.system(size: 16, weight: .semibold))
            Text(filtered ? "试试其他关键词或筛选条件" : ideas ? "先写一句话，随时展开继续写。" : "把下一步要做的事放在这里。")
                .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button { if filtered { space.switchPage(space.project.page) } else { space.begin(ideas ? .draft : .todo) } } label: {
                Label(filtered ? "清除筛选" : ideas ? "记录灵感" : "新建任务", systemImage: filtered ? "xmark" : "plus")
                    .font(.system(size: 13, weight: .medium)).padding(.horizontal, 16).frame(height: 31)
                    .foregroundStyle(Color.panel).background(Color.sea, in: RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.plain).padding(.top, 7)
            Spacer()
            Spacer().frame(height: 58)
        }.frame(maxWidth: .infinity)
    }

    private func section(_ state: Entry.State, count: Int) -> some View {
        Button {
            if collapsed.contains(state) { collapsed.remove(state) } else { collapsed.insert(state) }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: collapsed.contains(state) ? "chevron.right" : "chevron.down").font(.system(size: 10))
                Text(state.isDraft ? "继续草稿" : state.rawValue)
                Text("\(count)").foregroundStyle(.tertiary)
                Spacer()
            }.font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.top, 19).padding(.bottom, 7)
    }

    private func related(_ item: Entry) -> [Entry] {
        space.entries.filter { ($0.group == item.id || $0.source == item.id) && !$0.archived && ($0.state.isOpen || $0.state == .done) }
    }

    private func noteRow(_ item: Entry) -> some View {
        HStack(alignment: .top, spacing: 9) {
            if item.state.isOpen || item.state == .done {
                Button { space.move(item, to: item.state == .done ? .todo : .done) } label: {
                    Image(systemName: item.state == .done ? "checkmark.circle.fill" : item.state == .doing ? "circle.dotted" : "circle")
                        .font(.system(size: 16)).foregroundStyle(item.state == .todo ? Color.secondary : Color.sea)
                }.buttonStyle(.plain).disabled(item.archived).help(item.state == .done ? "重新打开" : "完成")
            }
            Button {
                if item.state == .group { group = item } else { space.edit(item) }
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.displayTitle).font(.system(size: 13, weight: .medium)).lineLimit(2).strikethrough(item.state == .done)
                    if item.state == .group || item.state == .decomposed {
                        let children = related(item)
                        Text(children.isEmpty ? "暂无活动任务" : "已完成 \(children.filter { $0.state == .done }.count) / \(children.count)")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if let group = item.group, let parent = space.entries.first(where: { $0.id == group }) {
                        Text(parent.displayTitle).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                    } else if !item.body.isEmpty && item.displayTitle != item.body.trimmed {
                        Text(item.body).font(.caption).lineLimit(2).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if item.state == .todo && !item.archived {
                Button { space.move(item, to: .doing) } label: { Image(systemName: "play").font(.caption) }
                    .buttonStyle(.plain).help("开始任务")
            }
            Menu { actions(item) } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 20)
        }
        .padding(.vertical, 11).padding(.horizontal, 3)
        .overlay(alignment: .bottom) { Color.hairline.frame(height: 1) }
        .contextMenu { actions(item) }
        .draggable(item.id.uuidString)
        .dropDestination(for: String.self) { values, _ in
            guard item.state == .todo, let value = values.first else { return false }
            var ordered = rows(.todo)
            guard let from = ordered.firstIndex(where: { $0.id.uuidString == value }),
                  let to = ordered.firstIndex(where: { $0.id == item.id }), from != to else { return false }
            let moved = ordered.remove(at: from)
            ordered.insert(moved, at: to)
            for i in ordered.indices { ordered[i].rank = i; ordered[i].revision += 1 }
            do { try space.store.save(ordered); ordered.forEach { space.accept($0) }; return true }
            catch { space.message = error.localizedDescription; return false }
        }
    }

    @ViewBuilder private func actions(_ item: Entry) -> some View {
        if !item.archived {
            if item.state == .todo { Button("开始") { space.move(item, to: .doing) } }
            if item.state == .doing { Button("放回待办") { space.move(item, to: .todo) } }
            if item.state.isOpen { Button("完成") { space.move(item, to: .done) } }
            if item.state == .done { Button("重新打开") { space.move(item, to: .todo) } }
            if item.state == .idea { Button("直接转为任务") { space.convertToTask(item) } }
            if item.state.isOpen || [.idea, .decomposed].contains(item.state) {
                Button("复制拆解提示词") { space.copyPrompt(item) }
                Button("粘贴拆解结果…") { space.openImport(item) }
            }
            Divider()
        }
        Button(item.archived ? "恢复" : "归档") {
            if space.batches.contains(where: { $0.snapshot.id == item.id && $0.result == nil }) && !item.archived {
                guard confirm("还有待确认的拆解结果", "归档后需要先恢复才能继续导入。", action: "归档") else { return }
            }
            space.modify(item) { $0.archived.toggle() }
        }
    }
}
