import Foundation

struct ConflictBlock {
    let range: Range<String.Index>
    let local: String
    let base: String?
    let incoming: String

    static func scan(_ text: String, width: Int) -> (blocks: [Self], markers: Bool) {
        var blocks = [Self]()
        var start: Range<String.Index>?, ancestor: Range<String.Index>?, divider: Range<String.Index>?
        var markers = false
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            guard let symbol = line.first, "<|=>".contains(symbol) else { continue }
            let token = line.prefix { $0 == symbol }
            guard token.count == width, token.endIndex == line.endIndex || line[token.endIndex].isWhitespace else { continue }
            markers = true
            let end = line.endIndex == text.endIndex ? text.endIndex : text.index(after: line.endIndex)
            let span = line.startIndex..<end
            switch symbol {
            case "<":
                start = span
                ancestor = nil
                divider = nil
            case "|" where start != nil && divider == nil: ancestor = span
            case "=" where start != nil: divider = span
            case ">":
                if let opening = start, let split = divider {
                    let local = String(text[opening.upperBound..<(ancestor ?? split).lowerBound])
                    let base = ancestor.map { String(text[$0.upperBound..<split.lowerBound]) }
                    let incoming = String(text[split.upperBound..<span.lowerBound])
                    blocks.append(Self(range: opening.lowerBound..<end, local: local, base: base, incoming: incoming))
                }
                start = nil
                ancestor = nil
                divider = nil
            default: break
            }
        }
        return (blocks, markers)
    }
}

struct GitConflict: Identifiable, Sendable {
    var id: String { file.path }
    let session: MergeSession
    let file: Change
    let original: Data
    let base: String
    let local: String
    let incoming: String
    let width: Int
    var initial: String { String(decoding: original, as: UTF8.self) }
}

extension Git {
    private static let unsupportedConflict = UserError("二进制、删除、重命名、链接或特殊格式冲突，请在此仓库的终端处理，再刷新列表。")

    private static func localFile(_ repo: Repository, path: String) throws -> (url: URL, data: Data, mode: Int) {
        let root = repo.root.resolvingSymlinksInPath()
        let url = root.appendingPathComponent(path)
        guard !path.hasPrefix("/"), !path.split(separator: "/").contains(".."),
              url.resolvingSymlinksInPath().path == url.path, url.inside(root) else { throw unsupportedConflict }
        let attr = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attr[.type] as? FileAttributeType == .typeRegular, let mode = attr[.posixPermissions] as? Int,
              let size = attr[.size] as? Int, size <= 1_000_000 else {
            throw UserError("仅支持 1 MB 以内的普通文本冲突，请在仓库终端处理。")
        }
        let data = try Data(contentsOf: url)
        guard !data.contains(0), String(data: data, encoding: .utf8) != nil else { throw unsupportedConflict }
        return (url, data, mode)
    }

    static func conflict(_ session: MergeSession, file: Change) async throws -> GitConflict {
        guard session.conflicts.contains(file), ["UU", "AA"].contains(file.xy) else { throw unsupportedConflict }
        let repo = session.repo
        let original = try localFile(repo, path: file.path).data
        var versions = [Int: String]()
        for line in session.index.split(separator: 0) {
            let pair = line.split(separator: 9, maxSplits: 1)
            guard pair.count == 2, pair[1].elementsEqual(file.path.utf8) else { continue }
            let parts = String(decoding: pair[0], as: UTF8.self).split(separator: " ")
            guard parts.count == 3, ["100644", "100755"].contains(parts[0]), let stage = Int(parts[2]) else {
                throw unsupportedConflict
            }
            let data = try await run(repo.root, ["cat-file", "blob", String(parts[1])], limit: 1_000_000)
            guard !data.contains(0), let version = String(data: data, encoding: .utf8) else { throw unsupportedConflict }
            versions[stage] = version
        }
        guard let local = versions[2], let incoming = versions[3] else { throw unsupportedConflict }
        let attr = try await run(repo.root, ["check-attr", "-z", "conflict-marker-size", "merge", "diff", "--", file.path])
        let values = try records(attr, fields: 3)
        guard values.count == 3, !["binary", "unset"].contains(values[1][2]), values[2][2] != "unset" else {
            throw unsupportedConflict
        }
        let width = Int(values[0][2]) ?? 7
        guard (1...1024).contains(width) else { throw unsupportedConflict }
        try await validateSession(session)
        return GitConflict(session: session, file: file, original: original, base: versions[1] ?? "",
                           local: local, incoming: incoming, width: width)
    }

    static func resolve(_ conflict: GitConflict, result: String) async throws {
        guard result.utf8.count <= 1_000_000 else { throw UserError("合并结果超过 1 MB，请在仓库终端处理。") }
        guard !result.contains("\0"), !ConflictBlock.scan(result, width: conflict.width).markers else {
            throw UserError("结果中仍有冲突标记，请逐块处理或手动编辑。")
        }
        let session = conflict.session, path = conflict.file.path
        try await validateSession(session)
        let file = try localFile(session.repo, path: path)
        guard file.data == conflict.original else {
            throw UserError("文件已在其他工具中修改，未覆盖。请复制需要保留的结果，再刷新。")
        }
        let data = Data(result.utf8)
        if data != file.data {
            try data.write(to: file.url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: file.mode & 0o777], ofItemAtPath: file.url.path)
        }
        do {
            try await validateSession(session)
            guard try localFile(session.repo, path: path).data == data else { throw UserError("文件又有变化。") }
            _ = try await run(session.repo.root, ["add", "--", path])
            guard try await run(session.repo.root, ["ls-files", "--unmerged", "-z", "--", path]).isEmpty else {
                throw UserError("索引中仍有冲突。")
            }
        } catch {
            throw UserError("结果已写入，尚未核实解决状态。请检查文件后刷新。\(error.localizedDescription)")
        }
    }
}
