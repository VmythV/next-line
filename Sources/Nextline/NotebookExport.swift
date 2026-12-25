import AppKit
import UniformTypeIdentifiers

struct NotebookExport: Codable, Sendable {
    let project: String
    let entries: [Entry]

    func data(json: Bool) throws -> Data {
        if json {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let portable = entries.map { item in
                var copy = item
                copy.gitLinks = item.gitLinks?.map { link in
                    var value = link
                    value.worktreeID = nil
                    return value
                }
                return copy
            }
            return try encoder.encode(NotebookExport(project: project, entries: portable))
        }
        var text = "# \(project)\n"
        for entry in entries {
            text += "\n## \(entry.displayTitle.replacingOccurrences(of: "\n", with: " "))\n\n"
            text += "\(entry.state.rawValue)\(entry.archived ? " · 已归档" : "") · \(entry.updated.ISO8601Format())\n"
            if let priority = entry.priority { text += "\n优先级 · \(priority.rawValue)\n" }
            if let day = entry.plannedDay { text += "\n计划日期 · \(day.formatted(date: .numeric, time: .omitted))\n" }
            if !entry.tagLine.isEmpty { text += "\n\(entry.tagLine)\n" }
            for link in entry.gitLinks ?? [] {
                text += "\n- Git · \(link.repository) · \(link.reference)\n"
            }
            if !entry.body.isEmpty { text += "\n\(entry.body)\n" }
            if !entry.acceptance.isEmpty {
                text += "\n### 验收条件\n\n"
                for item in entry.acceptance {
                    text += "- [\(item.checked ? "x" : " ")] \(item.text)\n"
                }
            }
        }
        return Data(text.utf8)
    }
}

extension Workspace {
    func backup(manual: Bool = false) {
        let now = Date.now
        guard !backingUp else { return }
        if manual {
            guard spaces.allSatisfy({ $0.flush() }) else {
                selected.message = "还有内容未保存，未创建手动备份。"
                return
            }
        } else {
            guard lastBackup.map({ !Calendar.current.isDate($0, inSameDayAs: now) }) ?? true,
                  spaces.count > 1 || !selected.entries.isEmpty else { return }
        }
        backingUp = true
        Task {
            defer { backingUp = false }
            do {
                let url = try await Task.detached(priority: .utility) { [store] in
                    try store.backup(manual: manual, date: now)
                }.value
                if manual {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } else { lastBackup = now }
            } catch { selected.message = "备份失败 · \(error.localizedDescription)" }
        }
    }

    func exportNotebook(json: Bool) {
        let space = selected
        guard space.flush() else { return }
        let notebook = NotebookExport(project: space.project.name, entries: space.entries)
        let panel = NSSavePanel()
        panel.title = "导出灵感与任务"
        panel.message = "「\(notebook.project)」共 \(notebook.entries.count) 条记录，包含草稿和已归档内容。文件为明文，请妥善保存。"
        panel.allowedContentTypes = [json ? .json : UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = "Nextline." + (json ? "json" : "md")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard !url.inside(store.directory) else {
            selected.message = "请将导出文件保存在应用数据目录之外。"
            return
        }
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try notebook.data(json: json).write(to: url, options: .atomic)
                }.value
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch { selected.message = "导出失败 · \(error.localizedDescription)" }
        }
    }
}
