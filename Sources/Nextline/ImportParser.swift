import Foundation
import Markdown

enum ImportParser {
    static func parse(_ input: String) throws -> [Candidate] {
        let source = input.trimmed
        guard source.utf8.count <= 2_000_000 else { throw UserError("内容过长，请分批导入。") }
        let document = Document(parsing: source)
        if document.childCount == 1, let code = document.child(at: 0) as? CodeBlock,
           code.language?.lowercased() == "json" || code.language == nil {
            return try json(code.code)
        }
        if source.hasPrefix("{") || source.hasPrefix("[") { return try json(source) }
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines)
        var items: [Candidate] = []
        for list in document.children where list is OrderedList || list is UnorderedList {
            for case let item as ListItem in list.children {
                guard let range = item.range, let paragraph = item.child(at: 0) as? Paragraph else { continue }
                let title = paragraph.children.prefix { !($0 is SoftBreak || $0 is LineBreak) }
                    .compactMap { ($0 as? InlineMarkup)?.plainText }.joined().trimmed
                let start = range.lowerBound.line
                let end = min(lines.count, range.upperBound.line)
                let details = start < end ? lines[start..<end].joined(separator: "\n").trimmed : ""
                items.append(Candidate(title: title, body: details, selected: item.checkbox != .checked))
            }
        }
        guard !items.isEmpty else { throw UserError("没有找到任务，请粘贴 Markdown 列表或 JSON 任务清单。") }
        return items
    }

    private static func json(_ text: String) throws -> [Candidate] {
        let object: Any
        do { object = try JSONSerialization.jsonObject(with: Data(text.utf8)) }
        catch { throw UserError("JSON 格式有误，检查括号、逗号和引号后重试。") }
        guard let items = (object as? [String: Any])?["tasks"] as? [Any] ?? object as? [Any], !items.isEmpty else {
            throw UserError("需要一个非空的 tasks 数组。")
        }
        let results = items.enumerated().map { i, value -> Candidate in
            let fields = value as? [String: Any] ?? [:]
            let title = (fields["title"] as? String)?.trimmed ?? ""
            return Candidate(title: title, body: fields["description"] as? String ?? "",
                             acceptance: fields["acceptance"] as? [String] ?? [], selected: !title.isEmpty,
                             problem: title.isEmpty ? "第 \(i + 1) 项缺少有效标题" : nil)
        }
        guard results.contains(where: { !$0.title.isEmpty }) else { throw UserError("清单里没有有效的任务标题。") }
        return results
    }
}
