import Foundation

struct Project: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var name: String
    var path: String
    var isHome = false
    var archived = false
    var tabs: [ShellTab]
    var activeTab: UUID?
    var page: Page = .tasks
    var taskList: NotebookState?
    var ideaList: NotebookState?
    var promptTemplate: String?
    var includedRepos: [String] = []
    var ignoredRepos: [String] = []
    var gitDrafts: [String: String] = [:]
    var gitSummary: String?
    var gitFetches: [String: FetchStamp]?
    var gitAliases: [String: String]?
    var gitView: GitViewState?
    var gitVisible = false

    enum Page: String, Codable { case tasks = "任务", ideas = "灵感" }

    init(directory: URL, home: Bool = false) {
        id = UUID()
        let dir = directory.standardizedFileURL.resolvingSymlinksInPath()
        name = home ? "主目录" : dir.lastPathComponent
        path = dir.path
        isHome = home
        let first = ShellTab(title: "终端 1")
        tabs = [first]
        activeTab = first.id
    }

    var directory: URL { URL(fileURLWithPath: path, isDirectory: true) }

    mutating func relocate(to destination: String) {
        let origin = path
        func rebased(_ key: String) -> String {
            guard key == origin || key.hasPrefix(origin + "/") || key.hasPrefix(origin + "\0") else { return key }
            return destination + key.dropFirst(origin.count)
        }
        includedRepos = includedRepos.map(rebased)
        ignoredRepos = ignoredRepos.map(rebased)
        gitAliases = gitAliases.map { Dictionary($0.map { (rebased($0.key), $0.value) }, uniquingKeysWith: { first, _ in first }) }
        // A draft key also contains the Git directory's device and inode. A different checkout cannot claim it.
        for (key, draft) in gitDrafts where key != rebased(key) && gitDrafts[rebased(key)] == nil {
            gitDrafts[rebased(key)] = draft
            gitDrafts[key] = nil
        }
        if let selection = gitView?.selectedID { gitView?.selectedID = rebased(selection) }
        if let scope = gitView?.scope { gitView?.scope = rebased(scope) }
        gitSummary = nil
        gitFetches = nil
        path = destination
    }

    var accessible: Bool { Self.accessible(path) }
    static func accessible(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && isDirectory.boolValue && FileManager.default.isExecutableFile(atPath: path)
    }
}

struct NotebookState: Codable, Equatable, Sendable {
    var query = ""
    var filter: Entry.State?
    var priority: Entry.Priority?
    var archived = false
    var collapsed = Set<Entry.State>()
    var selected: UUID?

    var filtered: Bool { !query.isEmpty || filter != nil || priority != nil || archived }
}

extension URL {
    var shortPath: String { (path as NSString).abbreviatingWithTildeInPath }
    func inside(_ directory: URL) -> Bool {
        resolvingSymlinksInPath().standardizedFileURL.pathComponents
            .starts(with: directory.resolvingSymlinksInPath().standardizedFileURL.pathComponents)
    }
}

struct ShellTab: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var title: String
    var root: Split
    var focused: UUID

    init(title: String) {
        id = UUID()
        self.title = title
        focused = UUID()
        root = .pane(focused)
    }
}

indirect enum Split: Codable, Equatable, Sendable {
    case pane(UUID)
    case pair(vertical: Bool, fraction: Double, first: Split, second: Split)

    var leaves: [UUID] {
        switch self {
        case .pane(let id): [id]
        case .pair(_, _, let a, let b): a.leaves + b.leaves
        }
    }

    func replacing(_ id: UUID, with replacement: Split?) -> Split? {
        switch self {
        case .pane(let key): return key == id ? replacement : self
        case let .pair(vertical, fraction, a, b):
            guard let first = a.replacing(id, with: replacement) else { return b }
            guard let second = b.replacing(id, with: replacement) else { return a }
            return .pair(vertical: vertical, fraction: fraction, first: first, second: second)
        }
    }
}

struct Entry: Codable, Identifiable, Equatable, Sendable {
    enum State: String, Codable, CaseIterable, Sendable {
        case draft = "草稿", idea = "未整理", decomposed = "已拆解"
        case taskDraft = "任务草稿", todo = "待开始", doing = "进行中", done = "已完成"
        case group = "任务组", replaced = "已替换"
        var isIdea: Bool { [.draft, .idea, .decomposed].contains(self) }
        var isDraft: Bool { self == .draft || self == .taskDraft }
        var isOpen: Bool { self == .todo || self == .doing }
    }
    struct Condition: Codable, Identifiable, Equatable, Sendable {
        var id = UUID()
        var text: String
        var checked = false
    }
    let id: UUID
    let projectID: UUID
    var state: State
    var title: String
    var body: String
    var acceptance: [Condition] = []
    var tags: [String]?
    var priority: Priority?
    var plannedDay: Date?
    var gitLinks: [TaskGitLink]?
    var archived = false
    var source: UUID?
    var group: UUID?
    var batchID: UUID?
    var splitState: State?
    var rank = 0
    var revision = 0
    var created = Date()
    var updated = Date()
    var firstStarted: Date?
    var started: Date?
    var completed: Date?

    init(project: UUID, state: State, title: String = "", body: String = "") {
        id = UUID()
        projectID = project
        self.state = state
        self.title = title
        self.body = body
    }

    var displayTitle: String {
        if !title.trimmed.isEmpty { return title.trimmed }
        return body.split(whereSeparator: \.isNewline).lazy.map { String($0).trimmed }
            .first { !$0.isEmpty } ?? "未命名"
    }
    var hasContent: Bool {
        !title.trimmed.isEmpty || !body.trimmed.isEmpty || acceptance.contains { !$0.text.trimmed.isEmpty }
    }
    var searchable: String { ([title, body, tagLine] + acceptance.map(\.text)).joined(separator: "\n") }
    var canSplit: Bool { !archived && (state.isOpen || state == .idea || state == .decomposed) }

    func excerpt(matching terms: [String]) -> String? {
        for value in [body] + acceptance.map(\.text) where !value.isEmpty {
            if terms.isEmpty { return String(value.prefix(140)) }
            for term in terms {
                if let found = value.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], locale: .current) {
                    let before = value[..<found.lowerBound].suffix(18)
                    return (before.startIndex == value.startIndex ? "" : "…") +
                        String(value[before.startIndex...].prefix(140)).replacingOccurrences(of: "\n", with: " ")
                }
            }
        }
        return nil
    }

    mutating func move(to next: State, at now: Date = .now) {
        if next == .doing {
            started = now
            firstStarted = firstStarted ?? now
        }
        if next == .done { completed = now }
        if next == .todo { completed = nil }
        state = next
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var matchingTitle: String { split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased() }
}

struct Candidate: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var title: String
    var body = ""
    var acceptance: [String] = []
    var selected = true
    var problem: String?
}

struct ImportBatch: Codable, Identifiable, Sendable {
    let id: UUID
    let snapshot: Entry
    var items: [Candidate]
    var created = Date()
    var result: [UUID]?

    init(snapshot: Entry, items: [Candidate], existing: [Entry]) {
        self.id = UUID()
        self.snapshot = snapshot
        var seen = Set(existing.filter {
            $0.projectID == snapshot.projectID && $0.id != snapshot.id && !$0.archived && [.todo, .doing, .done].contains($0.state)
        }.map { $0.title.matchingTitle })
        self.items = items.map { original in
            var item = original
            if item.problem != nil || item.title.trimmed.isEmpty || !seen.insert(item.title.matchingTitle).inserted {
                item.selected = false
            }
            return item
        }
    }

    func entries(for source: Entry, startingAt rank: Int) throws -> [Entry] {
        guard source.projectID == snapshot.projectID, source.id == snapshot.id, source.canSplit,
              source.state.isIdea == snapshot.state.isIdea else {
            throw UserError("来源已归档、完成或发生变化，请先检查原条目。")
        }
        let chosen = items.filter(\.selected)
        guard !chosen.isEmpty, chosen.allSatisfy({ !$0.title.trimmed.isEmpty && $0.problem == nil }) else {
            throw UserError("请先选择任务，核对错误并填写有效标题。")
        }
        return chosen.enumerated().map { index, item in
            var entry = Entry(project: source.projectID, state: .todo, title: item.title.trimmed, body: item.body)
            entry.tags = source.tags
            entry.priority = source.priority
            entry.plannedDay = source.plannedDay
            entry.acceptance = item.acceptance.map(\.trimmed).filter { !$0.isEmpty }.map { .init(text: $0) }
            entry.rank = rank + index
            entry.batchID = id
            entry.source = source.id
            entry.group = source.state.isIdea ? nil : (source.group ?? source.id)
            return entry
        }
    }
}

struct UserError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
