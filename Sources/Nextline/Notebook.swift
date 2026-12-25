import SwiftUI

extension Space {
    var page: Project.Page { resultIDs == nil ? project.page : .tasks }

    var notebook: NotebookState {
        get { resultIDs == nil ? (project.page == .ideas ? project.ideaList : project.taskList) ?? NotebookState() : NotebookState() }
        set {
            guard resultIDs == nil else { return }
            if project.page == .ideas { project.ideaList = newValue } else { project.taskList = newValue }
        }
    }

    func switchPage(_ page: Project.Page) {
        resultIDs = nil
        project.page = page
    }

    func clearFilters() {
        if resultIDs != nil { resultIDs = nil; return }
        notebook = NotebookState(collapsed: notebook.collapsed, selected: notebook.selected)
    }

    func showImported(_ ids: [UUID]) {
        resultIDs = Set(ids)
        recentImport = nil
    }

    func sections() -> [Entry.State: [Entry]] {
        let options = notebook
        let ideas = page == .ideas
        let matching = entries.filter { item in
            if let resultIDs { return resultIDs.contains(item.id) && item.state != .replaced }
            return item.state.isIdea == ideas && item.state != .replaced && item.archived == options.archived
                && (!item.state.isDraft || item.hasContent)
                && (options.filter == nil || item.state == options.filter)
                && (options.priority == nil || item.priorityLevel == options.priority)
                && (options.query.isEmpty || item.searchable.localizedCaseInsensitiveContains(options.query))
        }
        return Dictionary(grouping: matching, by: \.state).mapValues { rows in
            rows.sorted {
                switch $0.state {
                case .todo: return $0.rank < $1.rank
                case .doing: return ($0.started ?? $0.created) > ($1.started ?? $1.created)
                case .done: return ($0.completed ?? $0.updated) > ($1.completed ?? $1.updated)
                default: return $0.updated > $1.updated
                }
            }
        }
    }

    func moveTodo(_ id: UUID, to target: UUID) -> Bool {
        var ordered = entries.filter { $0.state == .todo }.sorted { $0.rank < $1.rank }
        guard let from = ordered.firstIndex(where: { $0.id == id && !$0.archived }),
              let to = ordered.firstIndex(where: { $0.id == target && !$0.archived }), from != to else { return false }
        ordered.insert(ordered.remove(at: from), at: to)
        let changed = ordered.indices.compactMap { index -> Entry? in
            var entry = ordered[index]
            guard entry.rank != index else { return nil }
            entry.rank = index
            entry.revision += 1
            return entry
        }
        do {
            try store.save(changed)
            let byID = Dictionary(uniqueKeysWithValues: changed.map { ($0.id, $0) })
            entries = entries.map { byID[$0.id] ?? $0 }
            return true
        } catch { message = error.localizedDescription; return false }
    }
}

struct Notebook: View {
    @Bindable var space: Space
    @FocusState private var searching: Bool
    @ViewState private var organizing: Entry?
    private var ideas: Bool { space.page == .ideas }
    private var states: [Entry.State] { ideas ? [.draft, .idea, .decomposed] : [.taskDraft, .doing, .todo, .done, .group] }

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
                if space.resultIDs == nil {
                    Menu {
                        Button("全部") { space.clearFilters() }
                        ForEach(states, id: \.self) { state in
                            Button(state.rawValue) { space.notebook.filter = state; space.notebook.archived = false }
                        }
                        Divider()
                        if !ideas {
                            Menu("优先级") {
                                Button("不限优先级") { space.notebook.priority = nil }
                                ForEach(Entry.Priority.allCases, id: \.self) { level in
                                    Button(level.rawValue) { space.notebook.priority = level }
                                }
                            }
                        }
                        Button("已归档") { space.notebook.filter = nil; space.notebook.archived = true }
                    } label: { Image(systemName: "line.3.horizontal.decrease").frame(width: 24) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 25).help("筛选与归档")
                }
                Glyph("plus", ideas ? "新建灵感  ⌘N" : "新建任务  ⇧⌘N") { space.begin(ideas ? .draft : .todo) }
            }
            .padding(.leading, 18).padding(.trailing, 12).frame(height: 47)
            Divider()
            if let ids = space.resultIDs {
                HStack {
                    Text("本次导入 · \(ids.count) 条").fontWeight(.medium)
                    Spacer()
                    Button("返回\(space.project.page.rawValue)列表") { space.resultIDs = nil }
                        .buttonStyle(.plain).foregroundStyle(Color.sea)
                }.padding(.horizontal, 17).padding(.top, 14)
            } else {
                search
                if let ids = space.recentImport {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                        Text("已加入 \(ids.count) 条待办")
                        Spacer()
                        Button("查看") { space.showImported(ids) }
                        Glyph("xmark", "关闭提示", size: 10) { space.recentImport = nil }
                    }.font(.callout).foregroundStyle(Color.sea).padding(.leading, 18).padding(.trailing, 12).padding(.top, 8)
                }
                let pending = space.batches.filter { $0.result == nil }
                if !pending.isEmpty {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(pending) { batch in
                                Button { space.reviewing = batch } label: {
                                    Label("\(batch.snapshot.displayTitle) · \(batch.items.count) 条待确认", systemImage: "tray.and.arrow.down")
                                        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(9)
                                        .background(Color.sea.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                                }.buttonStyle(.plain).foregroundStyle(Color.sea).padding(.horizontal, 15).padding(.top, 10)
                            }
                        }
                    }.frame(height: CGFloat(min(pending.count, 3)) * 46)
                }
            }
            let sections = space.sections()
            if sections.isEmpty {
                empty
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(states, id: \.self) { state in
                                if let list = sections[state] {
                                    section(state, count: list.count)
                                    if !space.notebook.collapsed.contains(state) {
                                        ForEach(list) { item in noteRow(item).id(item.id) }
                                    }
                                }
                            }
                        }.padding(.horizontal, 15).padding(.bottom, 22)
                    }
                    .onAppear {
                        if let selection = space.notebook.selected { reader.scrollTo(selection, anchor: .center) }
                    }
                }.id(space.resultIDs == nil ? space.page.rawValue : "本次导入")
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
        .sheet(item: $space.groupPreview) { item in RelatedTasks(space: space, item: item) }
        .sheet(item: $organizing) { item in
            PlanningForm(item) { priority, tags, today in
                _ = space.modify(item) { $0.organize(priority: priority, tags: tags, today: today) }
            }
        }
    }

    @ViewBuilder private var search: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(ideas ? "搜索灵感" : "搜索任务", text: $space.notebook.query).textFieldStyle(.plain).focused($searching)
                .onSubmit {
                    let matches = space.sections().values.flatMap { $0 }
                    guard matches.count == 1, let item = matches.first else { return }
                    if item.state == .group { space.groupPreview = item } else { space.edit(item) }
                }
            if !space.notebook.query.isEmpty { Glyph("xmark.circle.fill", "清空搜索", size: 12) { space.notebook.query = "" } }
        }
        .font(.system(size: 12)).padding(.horizontal, 9).frame(height: 31)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
        .padding(.horizontal, 15).padding(.top, 14)
        if space.notebook.archived || space.notebook.filter != nil || space.notebook.priority != nil {
            HStack {
                Text(space.notebook.archived ? "已归档" : space.notebook.filter?.rawValue ?? "")
                if let priority = space.notebook.priority { Text("优先级 · " + priority.rawValue) }
                Spacer()
                Button("清除筛选") { space.clearFilters() }.buttonStyle(.plain).foregroundStyle(Color.sea)
            }.font(.caption).padding(.horizontal, 17).padding(.top, 10)
        }
    }

    private func page(_ page: Project.Page, icon: String) -> some View {
        let selected = page == space.page
        return Button { space.switchPage(page) } label: {
            Label(page.rawValue, systemImage: icon).font(.system(size: 13, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.sea : .secondary).frame(height: 47)
                .overlay(alignment: .bottom) { if selected { Color.sea.frame(height: 2) } }
        }.buttonStyle(.plain)
    }

    private var empty: some View {
        let filtered = space.notebook.filtered || space.resultIDs != nil
        return VStack(spacing: 10) {
            Spacer()
            Image(systemName: filtered ? "magnifyingglass" : ideas ? "lightbulb" : "checklist")
                .font(.system(size: 29, weight: .regular)).foregroundStyle(Color.sea)
                .frame(width: 58, height: 58).background(Color.sea.opacity(0.085), in: RoundedRectangle(cornerRadius: 17))
            Text(filtered ? "没有匹配的记录" : ideas ? "记下第一个灵感" : "还没有任务").font(.system(size: 16, weight: .semibold))
            Text(filtered ? "试试其他关键词或筛选条件" : ideas ? "先写一句话，随时展开继续写。" : "把下一步要做的事放在这里。")
                .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button { if filtered { space.clearFilters() } else { space.begin(ideas ? .draft : .todo) } } label: {
                Label(filtered ? "清除筛选" : ideas ? "记录灵感" : "新建任务", systemImage: filtered ? "xmark" : "plus")
                    .font(.system(size: 13, weight: .medium)).padding(.horizontal, 16).frame(height: 31)
                    .foregroundStyle(Color.panel).background(Color.sea, in: RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.plain).padding(.top, 7)
            Spacer()
            Spacer().frame(height: 58)
        }.frame(maxWidth: .infinity)
    }

    private func section(_ state: Entry.State, count: Int) -> some View {
        let collapsed = space.notebook.collapsed.contains(state)
        return Button {
            if collapsed { space.notebook.collapsed.remove(state) } else { space.notebook.collapsed.insert(state) }
        } label: {
            HStack(spacing: 7) {
                if space.resultIDs == nil {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down").font(.system(size: 10))
                }
                Text(state.isDraft ? "继续草稿" : state.rawValue)
                Text("\(count)").foregroundStyle(.tertiary)
                Spacer()
            }.font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(space.resultIDs != nil).padding(.top, 19).padding(.bottom, 7)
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
                if item.state == .group { space.notebook.selected = item.id; space.groupPreview = item } else { space.edit(item) }
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.displayTitle).font(.system(size: 13, weight: .medium)).lineLimit(2).strikethrough(item.state == .done)
                    EntryBadges(entry: item)
                    if item.state == .group || item.state == .decomposed {
                        Text(space.progress(for: item)).font(.caption).foregroundStyle(.secondary)
                    } else if let group = item.group, let parent = space.entries.first(where: { $0.id == group }) {
                        Text(parent.displayTitle).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                    } else if !item.body.isEmpty && item.displayTitle != item.body.trimmed {
                        Text(item.body).font(.caption).lineLimit(2).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(item.displayTitle)
            if item.state == .todo && !item.archived {
                Button { space.move(item, to: .doing) } label: { Image(systemName: "play").font(.caption) }
                    .buttonStyle(.plain).help("开始任务")
            }
            Menu { actions(item) } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 20)
        }
        .padding(.vertical, 11).padding(.horizontal, 3)
        .background(space.notebook.selected == item.id ? Color.sea.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .bottom) { Color.hairline.frame(height: 1) }
        .contextMenu { actions(item) }
        .draggable(item.id.uuidString)
        .dropDestination(for: String.self) { values, _ in
            guard item.state == .todo, let value = values.first, let id = UUID(uuidString: value) else { return false }
            return space.moveTodo(id, to: item.id)
        }
    }

    @ViewBuilder private func actions(_ item: Entry) -> some View {
        if !item.archived {
            if item.state.isOpen {
                Button(item.planAction) {
                    space.modify(item) { $0.togglePlan() }
                }
            }
            Button(item.state.isIdea ? "编辑标签…" : "优先级与标签…") { organizing = item }
            Divider()
            if item.state == .todo { Button("开始") { space.move(item, to: .doing) } }
            if item.state == .doing { Button("放回待办") { space.move(item, to: .todo) } }
            if item.state.isOpen { Button("完成") { space.move(item, to: .done) } }
            if item.state == .done { Button("重新打开") { space.move(item, to: .todo) } }
            if item.state == .idea { Button("直接转为任务") { space.convertToTask(item) } }
            if item.canSplit {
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
