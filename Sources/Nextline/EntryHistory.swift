import SwiftUI

extension Space {
    func related(to item: Entry) -> [Entry] {
        var groups: Set<UUID> = [item.id]
        if item.state == .decomposed {
            for entry in entries where entry.source == item.id && entry.state == .group { groups.insert(entry.id) }
        }
        return entries.filter { $0.source == item.id || $0.group.map(groups.contains) == true }
            .sorted { $0.rank < $1.rank }
    }

    func progress(for item: Entry) -> String {
        let active = related(to: item).filter { !$0.archived && ($0.state.isOpen || $0.state == .done) }
        return active.isEmpty ? "暂无活动任务" : "已完成 \(active.filter { $0.state == .done }.count) / \(active.count)"
    }

    func sources(of entry: Entry) -> [Entry] {
        var result = [Entry]()
        var seen = Set([entry.id])
        var current = entry
        while let parent = current.source, seen.insert(parent).inserted {
            let original = batches.first { $0.id == current.batchID }?.snapshot
            guard let next = original ?? entries.first(where: { $0.id == parent }) else { break }
            result.append(next)
            current = next
        }
        return result
    }
}

struct EntryDetails: View {
    let entry: Entry
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(entry.displayTitle).font(.headline)
            if !entry.body.isEmpty { Text(entry.body) }
            ForEach(entry.acceptance) { condition in
                Label(condition.text, systemImage: condition.checked ? "checkmark.square" : "square")
                    .font(.callout)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
    }
}

struct BatchDetails: View {
    let batch: ImportBatch
    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 9) {
                Text("预览时的原文").foregroundStyle(.secondary)
                EntryDetails(entry: batch.snapshot)
                Divider()
                ForEach(batch.items) { candidate in
                    VStack(alignment: .leading, spacing: 4) {
                        Label(candidate.title.isEmpty ? "无标题" : candidate.title,
                              systemImage: candidate.selected ? "checkmark.circle" : "minus.circle")
                            .fontWeight(.medium)
                        if !candidate.selected { Text("未导入").font(.caption).foregroundStyle(.secondary) }
                        if !candidate.body.isEmpty { Text(candidate.body) }
                        ForEach(candidate.acceptance.indices, id: \.self) { i in Text("• " + candidate.acceptance[i]) }
                    }.textSelection(.enabled)
                }
            }.padding(.vertical, 8)
        } label: {
            Text("\(batch.created.formatted(date: .abbreviated, time: .shortened)) · 导入 \(batch.result?.count ?? 0) 条")
        }
    }
}

struct RelatedTasks: View {
    let space: Space
    let item: Entry
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let related = space.related(to: item)
        let sources = Set(related.map(\.id) + [item.id])
        let history = space.batches.filter { $0.result != nil && sources.contains($0.snapshot.id) }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(item.state == .group ? "任务组" : "关联任务").font(.title3.bold())
                Spacer()
                Text(space.progress(for: item)).foregroundStyle(.secondary)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let state = item.splitState, item.state == .group {
                        Text("原任务状态 · \(state.rawValue)").font(.caption).foregroundStyle(.secondary)
                    }
                    EntryDetails(entry: item)
                    Divider()
                    ForEach(related) { child in
                        if child.state == .replaced || child.state == .group {
                            DisclosureGroup("\(child.displayTitle) · \(child.state.rawValue)") { EntryDetails(entry: child) }
                                .foregroundStyle(.secondary)
                        } else {
                            Button {
                                dismiss()
                                space.edit(child)
                            } label: {
                                HStack {
                                    Text(child.displayTitle).lineLimit(2)
                                    Spacer()
                                    Text(child.archived ? "已归档" : child.state.rawValue).foregroundStyle(.secondary)
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                    if !history.isEmpty {
                        Divider()
                        Text("拆解记录").font(.headline)
                        ForEach(history) { batch in BatchDetails(batch: batch) }
                    }
                }.padding(.trailing, 6)
            }
            HStack {
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(22).frame(width: 460, height: 430)
    }
}
