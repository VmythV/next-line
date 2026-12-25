import Foundation
import Markdown

enum ImportParser {
    static func parse(_ input: String) throws -> [Candidate] {
        guard input.utf8.count <= 2_000_000 else { throw UserError("内容过长，请分批导入。") }
        let source = input.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if let first = source.first(where: { !$0.isWhitespace }), first == "{" || first == "[" { return try json(source) }
        let document = Document(parsing: source)
        if document.childCount == 1, let code = document.child(at: 0) as? CodeBlock,
           code.language?.lowercased() == "json" || code.language == nil {
            return try json(code.code)
        }
        let lines = source.components(separatedBy: "\n")
        var items: [Candidate] = []
        for list in document.children where list is OrderedList || list is UnorderedList {
            for case let item as ListItem in list.children {
                guard let range = item.range else { continue }
                let paragraph = item.child(at: 0) as? Paragraph
                let title = paragraph?.children.prefix { !($0 is SoftBreak || $0 is LineBreak) }
                    .compactMap { ($0 as? InlineMarkup)?.plainText }.joined().trimmed ?? ""
                if item.checkbox == nil && (title.hasSuffix("?") || title.hasSuffix("？")) { continue }
                let start = range.lowerBound.line
                let end = min(lines.count, range.upperBound.line)
                let details = start < end ? lines[start..<end].joined(separator: "\n").trimmed : ""
                items.append(Candidate(title: title, body: details, selected: !title.isEmpty && item.checkbox != .checked,
                                       problem: title.isEmpty ? "第 \(start) 行缺少任务标题" : nil))
            }
        }
        guard items.contains(where: { !$0.title.isEmpty }) else {
            throw UserError("没有找到明确的任务，请粘贴 Markdown 列表或 JSON 任务清单。")
        }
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
            var errors: [String] = []
            if title.isEmpty { errors.append("缺少有效标题") }
            if fields["description"] != nil && !(fields["description"] is String) { errors.append("描述应为文本") }
            if fields["acceptance"] != nil && !(fields["acceptance"] is [String]) { errors.append("验收条件应为文本数组") }
            return Candidate(title: title, body: fields["description"] as? String ?? "",
                             acceptance: (fields["acceptance"] as? [Any])?.compactMap { $0 as? String } ?? [],
                             selected: errors.isEmpty, problem: errors.isEmpty ? nil : "第 \(i + 1) 项" + errors.joined(separator: "，"))
        }
        guard results.contains(where: { !$0.title.isEmpty }) else { throw UserError("清单里没有有效的任务标题。") }
        return results
    }
}
