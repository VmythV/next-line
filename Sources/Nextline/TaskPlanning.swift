import SwiftUI

extension Entry {
    enum Priority: String, Codable, CaseIterable, Sendable {
        case high = "高", normal = "普通", low = "低"
        var order: Int { switch self { case .high: 0; case .normal: 1; case .low: 2 } }
    }

    static func normalizedTags(_ input: String) -> [String] {
        var seen = Set<String>()
        return input.split { $0.isWhitespace || ",，、".contains($0) }.compactMap { word in
            let tag = word.drop(while: { $0 == "#" })
            return !tag.isEmpty && seen.insert(tag.lowercased()).inserted ? String(tag) : nil
        }
    }

    func matches(_ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        let contents = searchable
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { contents.localizedCaseInsensitiveContains(String($0)) }
    }

    var priorityLevel: Priority { priority ?? .normal }

    var tagLine: String {
        (tags ?? []).map { "#" + $0 }.joined(separator: "  ")
    }

    func planned(on date: Date) -> Bool {
        plannedDay.map { Calendar.current.isDate($0, inSameDayAs: date) } ?? false
    }

    func planned(by date: Date) -> Bool {
        guard let plannedDay else { return false }
        return plannedDay <= date || planned(on: date)
    }

    var planAction: String {
        if !planned(by: .now) { return "加入今天要做" }
        return state == .doing ? "清除计划日期（进行中仍会显示）" : "移出今天"
    }

    mutating func togglePlan() {
        plannedDay = planned(by: .now) ? nil : .now
    }

    mutating func organize(priority: Priority, tags: [String], today: Bool) {
        self.tags = tags.isEmpty ? nil : tags
        if !state.isIdea { self.priority = priority == .normal ? nil : priority }
        if (state.isOpen || state == .taskDraft) && today != planned(by: .now) {
            plannedDay = today ? .now : nil
        }
    }
}

struct EntryBadges: View {
    let entry: Entry
    var body: some View {
        let today = entry.state.isOpen && entry.planned(on: .now)
        if today || entry.priorityLevel != .normal || !entry.tagLine.isEmpty || entry.gitLinks != nil {
            HStack(spacing: 7) {
                if today { Label("今天", systemImage: "sun.max").foregroundStyle(Color.sea) }
                if entry.priorityLevel != .normal {
                    Label(entry.priorityLevel.rawValue, systemImage: "flag.fill")
                        .foregroundStyle(entry.priorityLevel == .high ? Color.orange : .secondary)
                }
                if let links = entry.gitLinks { Label("Git \(links.count)", systemImage: "link").foregroundStyle(.secondary) }
                if !entry.tagLine.isEmpty { Text(entry.tagLine).foregroundStyle(.secondary) }
            }.lineLimit(1).font(.caption)
        }
    }
}

struct PlanningForm: View {
    let item: Entry
    let save: (Entry.Priority, [String], Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var priority: Entry.Priority
    @ViewState private var tags: String
    @ViewState private var today: Bool

    init(_ item: Entry, save: @escaping (Entry.Priority, [String], Bool) -> Void) {
        self.item = item
        self.save = save
        _priority = .init(initialValue: item.priorityLevel)
        _tags = .init(initialValue: (item.tags ?? []).joined(separator: "，"))
        _today = .init(initialValue: item.planned(by: .now))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(item.displayTitle).font(.headline).lineLimit(2)
            if item.state.isOpen || item.state == .taskDraft {
                Toggle("加入今天要做", isOn: $today)
            }
            if !item.state.isIdea {
                Picker("优先级", selection: $priority) {
                    ForEach(Entry.Priority.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
            }
            TextField("标签，用空格或逗号分隔", text: $tags)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    save(priority, Entry.normalizedTags(tags), today)
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(18).frame(width: 335)
    }
}
