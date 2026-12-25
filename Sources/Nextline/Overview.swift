import SwiftUI

enum OverviewMode: String {
    case today = "今天要做", search = "全部项目", choose = "选择已有任务"
}

struct OverviewDestination {
    let item: Entry?
    let query: OverviewQuery
}

struct OverviewQuery: Equatable, Identifiable {
    var id: OverviewMode { mode }
    var mode: OverviewMode
    var text = ""
    var includeArchived = false
    var page: Project.Page?
    var date = Date.now
    var selection: UUID?

    func excerpt(_ entry: Entry) -> String? {
        let terms = text.split(whereSeparator: \.isWhitespace)
        for value in [entry.body] + entry.acceptance.map(\.text) where !value.isEmpty {
            if terms.isEmpty { return String(value.prefix(140)) }
            for term in terms {
                if let found = value.range(of: String(term), options: [.caseInsensitive, .diacriticInsensitive], locale: .current) {
                    let before = value[..<found.lowerBound].suffix(18)
                    return (before.startIndex == value.startIndex ? "" : "…") +
                        String(value[before.startIndex...].prefix(140)).replacingOccurrences(of: "\n", with: " ")
                }
            }
        }
        return nil
    }

    @concurrent func results(_ records: [Entry], archived: Set<UUID>) async throws -> [Entry] {
        let terms = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let today = mode == .today
        let calendar = Calendar.current
        let matches = try records.filter { item in
            try Task.checkCancellation()
            guard item.state != .replaced, !item.state.isDraft || item.hasContent else { return false }
            if item.archived || archived.contains(item.projectID) {
                guard mode == .search && includeArchived else { return false }
            }
            if today {
                switch item.state {
                case .doing: break
                case .todo:
                    guard item.planned(by: date) else { return false }
                case .done:
                    guard let day = item.completed, calendar.isDate(day, inSameDayAs: date) else { return false }
                default: return false
                }
            } else if mode == .choose {
                guard item.state == .todo && !item.planned(by: date) else { return false }
            } else if let page, item.state.isIdea != (page == .ideas) { return false }
            guard !terms.isEmpty else { return true }
            let contents = item.searchable
            return terms.allSatisfy { contents.localizedCaseInsensitiveContains($0) }
        }
        return matches.sorted { a, b in
            if mode != .search {
                if (a.state == .done) != (b.state == .done) { return b.state == .done }
                if a.priorityLevel != b.priorityLevel { return a.priorityLevel.order < b.priorityLevel.order }
            }
            return a.updated > b.updated
        }
    }
}

extension Workspace {
    func showOverview(_ mode: OverviewMode) {
        guard window?.attachedSheet == nil, window?.composing != true, selected.flush() else { return }
        window?.makeKeyAndOrderFront(nil)
        overview = OverviewQuery(mode: mode)
    }

    func reveal(_ item: Entry?, from query: OverviewQuery) {
        guard let item else {
            newRecord(.todo, from: query)
            return
        }
        guard let space = spaces.first(where: { $0.id == item.projectID }),
              let live = space.entries.first(where: { $0.id == item.id }), live.state != .replaced else { return }
        if space.project.archived {
            guard confirm("恢复「\(space.project.name)」并打开记录？", "该项目已归档。恢复后会重新打开项目的终端。", action: "恢复并打开") else {
                overview = query
                return
            }
        }
        if space.importing != nil {
            space.cancelImport()
            guard space.importing == nil else { overview = query; return }
        }
        select(space)
        guard selected === space, space.closeEditor(refocus: false), space.saveReview(close: true) else { return }
        space.project.archived = false
        showArchive = false
        projectFilter = ""
        space.switchPage(live.state.isIdea ? .ideas : .tasks)
        if live.state == .group {
            space.notebook.selected = live.id
            space.groupPreview = live
        } else { space.edit(live) }
        space.overviewOrigin = query
        showInspector()
    }
}

extension Space {
    @discardableResult
    func resumeOverview() -> Bool {
        guard editor == nil, var query = overviewOrigin, let workspace, workspace.selected === self else { return false }
        overviewOrigin = nil
        query.date = .now
        query.selection = notebook.selected
        workspace.overview = query
        return true
    }
}

struct Overview: View {
    let workspace: Workspace
    @Binding var destination: OverviewDestination?
    @ViewState var query: OverviewQuery
    @ViewState private var matches = [Entry]()
    @ViewState private var displayed: OverviewQuery?
    @ViewState private var selection: UUID?
    @ViewState private var submitted: OverviewQuery?
    @ViewState private var warning: String?
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    private var today: Bool { query.mode == .today }
    private var choosing: Bool { query.mode == .choose }
    private var searching: Bool { displayed != query }
    private var filtered: Bool { !query.text.trimmed.isEmpty || (!today && query.page != nil) }
    private var createTitle: String { today ? "新建今日任务" : "新建任务" }

    @ViewBuilder private var chooseButton: some View {
        if workspace.spaces.contains(where: { space in
            !space.project.archived && space.entries.contains {
                $0.state == .todo && !$0.archived && !$0.planned(by: query.date)
            }
        }) {
            Button("从已有任务选择") {
                query = OverviewQuery(mode: .choose)
                focused = true
            }.buttonStyle(.plain).foregroundStyle(Color.sea)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            if choosing {
                Button("返回今天要做", systemImage: "chevron.left") {
                    query = OverviewQuery(mode: .today)
                    focused = true
                }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("关闭") { dismiss() }
            } else {
                Picker("查看范围", selection: $query.mode) {
                    Text("今天要做").tag(OverviewMode.today)
                    Text("全部项目").tag(OverviewMode.search)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if today {
                    if !matches.isEmpty {
                        chooseButton
                        Button(createTitle, systemImage: "plus") { open(nil) }
                            .help("在「\(workspace.selected.project.name)」中新建今日任务")
                    }
                } else {
                    Toggle("含归档", isOn: $query.includeArchived)
                    Picker("类型", selection: $query.page) {
                        Text("全部类型").tag(Project.Page?.none)
                        Text("灵感").tag(Project.Page?.some(.ideas))
                        Text("任务").tag(Project.Page?.some(.tasks))
                    }.labelsHidden().frame(width: 108)
                }
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.frame(height: 26)
            .overlay { if choosing { Text("选择已有任务").font(.headline) } }
    }

    var body: some View {
        VStack(spacing: 12) {
            toolbar
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索标题、正文、验收条件或 #标签", text: $query.text)
                    .textFieldStyle(.plain).focused($focused)
                    .onSubmit {
                        if searching { submitted = query }
                        else if let item = matches.first(where: { $0.id == selection }) { open(item) }
                    }
                    .onKeyPress(keys: [.upArrow, .downArrow]) { key in
                        guard !searching, let index = matches.firstIndex(where: { $0.id == selection }),
                              (workspace.window?.attachedSheet?.firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
                              key.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
                        let next = index + (key.key == .downArrow ? 1 : -1)
                        if matches.indices.contains(next) { selection = matches[next].id }
                        return .handled
                    }
                if !query.text.isEmpty {
                    Glyph("xmark.circle.fill", "清空搜索") {
                        query.text = ""
                        focused = true
                    }.foregroundStyle(.secondary)
                }
            }
            .padding(.leading, 11).padding(.trailing, 6).frame(height: 36)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                if today {
                    let done = matches.filter { $0.state == .done }.count
                    Text("\(query.date.formatted(.dateTime.month().day().weekday())) · 未完成 \(matches.count - done) · 已完成 \(done)")
                } else if choosing { Text("可加入今天的待办 · \(matches.count) 项") }
                else { Text("共 \(matches.count) 条记录") }
                Spacer()
                if searching { ProgressView().controlSize(.small) }
                else if !matches.isEmpty { Text(choosing ? "↑ ↓ 选择    ↩ 加入今天" : "↑ ↓ 选择    ↩ 打开").font(.caption) }
            }.foregroundStyle(.secondary).font(.callout).monospacedDigit().frame(height: 18)
            if let warning { Text(warning).foregroundStyle(.orange).lineLimit(2) }
            Divider()
            results.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(20).frame(width: 630, height: 460, alignment: .top)
        .onAppear { focused = true }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in query.date = .now }
        .task(id: query) { [query] in
            do {
                if !query.text.isEmpty && query.text != displayed?.text {
                    try await Task.sleep(for: .milliseconds(120))
                }
                let archived = Set(workspace.spaces.filter(\.project.archived).map(\.id))
                let result = try await query.results(workspace.spaces.flatMap(\.entries), archived: archived)
                try Task.checkCancellation()
                let target = displayed?.mode == query.mode ? selection : query.selection
                selection = result.first(where: { $0.id == target })?.id ?? result.first?.id
                matches = result
                displayed = query
                if submitted == query, let item = result.first(where: { $0.id == selection }) { open(item) }
                submitted = nil
            } catch { return }
        }
    }

    @ViewBuilder private var results: some View {
        if matches.isEmpty {
            if !searching { empty }
        } else {
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(matches) { item in
                            if let space = workspace.spaces.first(where: { $0.id == item.projectID }) {
                                row(item, space: space)
                                    .background(selection == item.id ? Color.sea.opacity(0.08) : .clear,
                                                in: RoundedRectangle(cornerRadius: 7))
                                    .id(item.id)
                                Divider()
                            }
                        }
                    }
                }
                .onChange(of: selection, initial: true) {
                    if let selection { reader.scrollTo(selection) }
                }
            }.disabled(searching)
        }
    }

    @ViewBuilder private var empty: some View {
        if filtered {
            EmptyState(symbol: "magnifyingglass", title: "没有匹配的记录",
                       detail: today ? "试试在全部项目中搜索，或清空关键词。" : "试试其他关键词或筛选条件。") {
                HStack(spacing: 16) {
                    if today {
                        Button("在全部项目中搜索") {
                            query = OverviewQuery(mode: .search, text: query.text)
                            focused = true
                        }.buttonStyle(EmptyActionStyle())
                    }
                    Button(today ? "清空搜索" : "清除筛选") {
                        query = OverviewQuery(mode: query.mode)
                        focused = true
                    }
                }
            }
        } else if choosing {
            Text("没有可加入的待办").foregroundStyle(.secondary)
        } else {
            let name = workspace.selected.project.name
            let shortName = name.count > 22 ? name.prefix(12) + "…" + name.suffix(8) : Substring(name)
            EmptyState(symbol: today ? "sun.max" : "tray",
                       title: today ? "今天还没有任务" : "还没有记录",
                       detail: today ? "在「\(shortName)」安排今天的任务，进行中的任务会自动加入。" : "所有项目的任务和灵感都会显示在这里。") {
                HStack(spacing: 16) {
                    Button(createTitle, systemImage: "plus") { open(nil) }
                        .buttonStyle(EmptyActionStyle()).help("添加到「\(name)」")
                    if today { chooseButton }
                }
            }
        }
    }

    private func open(_ item: Entry?) {
        if choosing {
            guard let item, let space = workspace.spaces.first(where: { $0.id == item.projectID }) else { return }
            change(item, in: space) {
                if space.modify(item, { $0.plannedDay = .now }) {
                    query = OverviewQuery(mode: .today, selection: item.id)
                    focused = true
                }
            }
            return
        }
        destination = OverviewDestination(item: item, query: item == nil ? OverviewQuery(mode: query.mode) : query)
        dismiss()
    }

    private func row(_ item: Entry, space: Space) -> some View {
        HStack(spacing: 12) {
            if !choosing && !space.project.archived && !item.archived && (item.state.isOpen || item.state == .done) {
                Button {
                    change(item, in: space) {
                        space.move(item, to: item.state == .done ? .todo : .done, keepToday: today)
                    }
                } label: {
                    Image(systemName: item.state == .done ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16)).foregroundStyle(Color.sea)
                        .frame(width: 26, height: 26).contentShape(Rectangle())
                }.buttonStyle(.plain).help(item.state == .done ? "重新打开" : "完成")
                    .accessibilityLabel((item.state == .done ? "重新打开" : "完成") + item.displayTitle)
            } else {
                Image(systemName: item.state.isIdea ? "lightbulb" : "checklist").foregroundStyle(Color.sea).frame(width: 26)
            }
            Button { open(item) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.displayTitle).font(.body.weight(.medium)).lineLimit(1).strikethrough(item.state == .done)
                    HStack(spacing: 7) {
                        Text(space.project.name).foregroundStyle(Color.sea).truncationMode(.middle)
                        Text(item.state.rawValue).fixedSize()
                        if space.project.archived || item.archived { Text("已归档") }
                        if today && item.state.isOpen && item.planned(by: query.date) && !item.planned(on: query.date) {
                            Text("往日未完成").foregroundStyle(.orange)
                        }
                        EntryBadges(entry: item, showToday: !today)
                    }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if !today, let excerpt = displayed?.excerpt(item) {
                        Text(excerpt).lineLimit(1).foregroundStyle(.secondary).font(.callout)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).help(space.project.path)
            if !space.project.archived && !item.archived && item.state == .todo {
                let planned = item.planned(by: query.date)
                Button(planned ? "移出今天" : "加入今天", systemImage: planned ? "sun.max.fill" : "sun.max") {
                    if choosing { open(item) }
                    else { change(item, in: space) { space.modify(item) { $0.togglePlan() } } }
                }.buttonStyle(.plain).font(.callout).foregroundStyle(planned ? Color.secondary : Color.sea)
                    .help(item.planAction).fixedSize()
            }
        }.padding(.vertical, 11).padding(.leading, 6).padding(.trailing, 12)
    }

    private func change(_ item: Entry, in space: Space, perform: () -> Void) {
        if space.editor?.entry.id == item.id && !space.closeEditor(refocus: false) {
            warning = "请先保存这条记录。"
            return
        }
        space.message = nil
        perform()
        warning = space.message
        query.date = .now
    }
}
