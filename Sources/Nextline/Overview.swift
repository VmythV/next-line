import SwiftUI

enum OverviewMode: String, Identifiable {
    case today = "今天要做", search = "全部项目"
    var id: Self { self }
}

struct OverviewQuery: Equatable {
    var mode: OverviewMode
    var text = ""
    var includeArchived = false
    var page: Project.Page?
    var date = Date.now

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
                guard !today && includeArchived else { return false }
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
            } else if let page, item.state.isIdea != (page == .ideas) { return false }
            guard !terms.isEmpty else { return true }
            let contents = item.searchable
            return terms.allSatisfy { contents.localizedCaseInsensitiveContains($0) }
        }
        return matches.sorted { a, b in
            if today {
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
        overview = mode
    }

    func reveal(_ item: Entry) {
        guard let space = spaces.first(where: { $0.id == item.projectID }),
              let live = space.entries.first(where: { $0.id == item.id }), live.state != .replaced else { return }
        if space.project.archived {
            guard confirm("恢复「\(space.project.name)」并打开记录？", "该项目已归档。恢复后会重新打开项目的终端。", action: "恢复并打开") else { return }
        }
        if space.importing != nil {
            space.cancelImport()
            guard space.importing == nil else { return }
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
        showInspector()
    }
}

struct Overview: View {
    let workspace: Workspace
    @Binding var destination: Entry?
    @ViewState var query: OverviewQuery
    @ViewState private var matches = [Entry]()
    @ViewState private var displayed: OverviewQuery?
    private var searching: Bool { displayed != query }
    @ViewState private var warning: String?
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    init(workspace: Workspace, mode: OverviewMode, destination: Binding<Entry?>) {
        self.workspace = workspace
        _destination = destination
        _query = .init(initialValue: OverviewQuery(mode: mode))
    }

    private var today: Bool { query.mode == .today }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Picker("查看范围", selection: $query.mode) {
                    Text("今天要做").tag(OverviewMode.today)
                    Text("全部项目").tag(OverviewMode.search)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 204)
                Spacer()
                if !today {
                    Toggle("含归档", isOn: $query.includeArchived)
                    Picker("类型", selection: $query.page) {
                        Text("全部类型").tag(Project.Page?.none)
                        Text("灵感").tag(Project.Page?.some(.ideas))
                        Text("任务").tag(Project.Page?.some(.tasks))
                    }.labelsHidden().frame(width: 108)
                }
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索标题、正文、验收条件或 #标签", text: $query.text)
                    .textFieldStyle(.plain).focused($focused)
                    .onSubmit { if matches.count == 1, let item = matches.first, !searching { open(item) } }
                if !query.text.isEmpty { Glyph("xmark.circle.fill", "清空搜索") { query.text = "" } }
            }.padding(10).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                if today {
                    let done = matches.filter { $0.state == .done }.count
                    Text("\(query.date.formatted(.dateTime.month().day().weekday())) · 待办 \(matches.count - done) · 已完成 \(done)")
                } else { Text("共 \(matches.count) 条记录") }
                Spacer()
                if searching { ProgressView().controlSize(.small) }
            }.foregroundStyle(.secondary).font(.callout)
            if let warning { Text(warning).foregroundStyle(.orange).lineLimit(2) }
            Divider()
            if matches.isEmpty {
                ContentUnavailableView(today && query.text.isEmpty ? "还没有今天的任务" : "没有匹配的记录",
                    systemImage: today ? "sun.max" : "magnifyingglass",
                    description: Text(today && query.text.isEmpty ? "从任务菜单选「加入今天要做」，进行中的任务也会显示在这里。" : "试试其他关键词或筛选条件。"))
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(matches) { item in
                            if let space = workspace.spaces.first(where: { $0.id == item.projectID }) {
                                row(item, space: space)
                                Divider()
                            }
                        }
                    }
                }.id(query.mode).disabled(searching)
            }
        }
        .padding(20).frame(width: 630, height: 460)
        .onAppear { focused = true }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in query.date = .now }
        .task(id: query) {
            do {
                if !query.text.isEmpty { try await Task.sleep(for: .milliseconds(120)) }
                let archived = Set(workspace.spaces.filter(\.project.archived).map(\.id))
                let result = try await query.results(workspace.spaces.flatMap(\.entries), archived: archived)
                try Task.checkCancellation()
                matches = result
                displayed = query
            } catch { return }
        }
    }

    private func open(_ item: Entry) {
        destination = item
        dismiss()
    }

    private func row(_ item: Entry, space: Space) -> some View {
        HStack(spacing: 12) {
            if !space.project.archived && !item.archived && (item.state.isOpen || item.state == .done) {
                Button {
                    change(item, in: space) { space.move(item, to: item.state == .done ? .todo : .done) }
                } label: {
                    Image(systemName: item.state == .done ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16)).foregroundStyle(Color.sea).frame(width: 22)
                }.buttonStyle(.plain).help(item.state == .done ? "重新打开" : "完成")
            } else {
                Image(systemName: item.state.isIdea ? "lightbulb" : "checklist").foregroundStyle(Color.sea).frame(width: 22)
            }
            Button { open(item) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.displayTitle).font(.body.weight(.medium)).lineLimit(1).strikethrough(item.state == .done)
                    HStack(spacing: 7) {
                        Text(space.project.name).foregroundStyle(Color.sea)
                        Text(item.state.rawValue)
                        if space.project.archived || item.archived { Text("已归档") }
                        if today && item.state.isOpen && item.planned(by: query.date) && !item.planned(on: query.date) {
                            Text("往日未完成").foregroundStyle(.orange)
                        }
                        EntryBadges(entry: item)
                    }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if !today, let excerpt = displayed?.excerpt(item) {
                        Text(excerpt).lineLimit(1).foregroundStyle(.secondary).font(.callout)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).help(space.project.path)
            if !space.project.archived && !item.archived && item.state.isOpen {
                Glyph(item.planned(by: query.date) ? "sun.max.fill" : "sun.max", item.planAction) {
                    change(item, in: space) { space.modify(item) { $0.togglePlan() } }
                }
            }
        }.padding(.vertical, 12).padding(.horizontal, 5)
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
