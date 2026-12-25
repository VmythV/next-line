import Foundation
import GRDB

final class Storage: Sendable {
    private let queue: DatabaseQueue
    let directory: URL

    init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        queue = try DatabaseQueue(path: directory.appendingPathComponent("Nextline.sqlite").path)
        var migrator = DatabaseMigrator()
        migrator.registerMigration("1") { db in
            try db.execute(sql: """
                CREATE TABLE projects (id TEXT PRIMARY KEY, data BLOB NOT NULL);
                CREATE TABLE entries (
                    id TEXT PRIMARY KEY, project TEXT NOT NULL REFERENCES projects(id),
                    revision INTEGER NOT NULL, data BLOB NOT NULL
                );
                CREATE INDEX project_entries ON entries(project);
                CREATE TABLE batches (
                    id TEXT PRIMARY KEY, source TEXT NOT NULL REFERENCES entries(id),
                    confirmed INTEGER NOT NULL DEFAULT 0, data BLOB NOT NULL
                );
                CREATE UNIQUE INDEX pending_batch ON batches(source) WHERE confirmed = 0;
                """)
        }
        try migrator.migrate(queue)
    }

    var backups: URL { directory.appendingPathComponent("Backups", isDirectory: true) }

    func backup(manual: Bool, date: Date = .now) throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: backups, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try files.attributesOfItem(atPath: backups.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw UserError("备份目录不是本地文件夹，请检查 Backups 路径。")
        }
        let day = date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        let name = manual ? "Manual-\(day)-\(UUID().uuidString)" : "Daily-\(day)"
        let target = backups.appendingPathComponent(name + ".sqlite")
        let existing = !manual && files.fileExists(atPath: target.path)
        if existing, try files.attributesOfItem(atPath: target.path)[.type] as? FileAttributeType != .typeRegular {
            throw UserError("当天的备份路径已被占用，请检查 Backups 文件夹。")
        }
        let temporary = backups.appendingPathComponent(".\(UUID().uuidString)")
        defer { try? files.removeItem(at: temporary) }
        var configuration = Configuration()
        configuration.readonly = existing
        let copy = try DatabaseQueue(path: (existing ? target : temporary).path, configuration: configuration)
        if !existing { try queue.backup(to: copy) }
        try copy.read { db in
            guard try String.fetchOne(db, sql: "PRAGMA quick_check") == "ok",
                  try Int.fetchOne(db, sql: "SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('projects','entries','batches')") == 3,
                  try Row.fetchOne(db, sql: "PRAGMA foreign_key_check") == nil else {
                throw UserError("备份校验失败，已保留原文件。请另做手动备份。")
            }
        }
        try copy.close()
        if existing { return target }
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        try files.moveItem(at: temporary, to: target)
        if !manual {
            let daily = try files.contentsOfDirectory(at: backups, includingPropertiesForKeys: [.isRegularFileKey])
                .filter { $0.lastPathComponent != target.lastPathComponent &&
                    $0.lastPathComponent.range(of: #"^Daily-\d{4}-\d{2}-\d{2}\.sqlite$"#, options: .regularExpression) != nil &&
                    (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
            for old in daily.dropFirst(6) { try files.removeItem(at: old) }
        }
        return target
    }

    func projects() throws -> [Project] {
        try queue.read { db in
            try Data.fetchAll(db, sql: "SELECT data FROM projects ORDER BY rowid")
                .map { try JSONDecoder().decode(Project.self, from: $0) }
        }
    }

    func save(_ project: Project) throws {
        let data = try JSONEncoder().encode(project)
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO projects(id, data) VALUES (?, ?)
                ON CONFLICT(id) DO UPDATE SET data = excluded.data
                """, arguments: [project.id.uuidString, data])
        }
    }

    func entries(in project: UUID) throws -> [Entry] {
        try queue.read { db in try Self.entries(in: project, db: db) }
    }

    private static func entries(in project: UUID, db: Database) throws -> [Entry] {
        try Data.fetchAll(db, sql: "SELECT data FROM entries WHERE project = ?", arguments: [project.uuidString])
            .map { try JSONDecoder().decode(Entry.self, from: $0) }
    }

    private static func write(_ entry: Entry, in db: Database) throws {
        let data = try JSONEncoder().encode(entry)
        try db.execute(sql: """
            INSERT INTO entries(id, project, revision, data) VALUES (?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET revision = excluded.revision, data = excluded.data
            WHERE entries.project = excluded.project AND entries.revision < excluded.revision
            """, arguments: [entry.id.uuidString, entry.projectID.uuidString, entry.revision, data])
        if db.changesCount == 0 {
            let saved = try Data.fetchOne(db, sql: "SELECT data FROM entries WHERE id = ?", arguments: [entry.id.uuidString])
            guard let saved, try JSONDecoder().decode(Entry.self, from: saved) == entry else {
                throw UserError("这条记录已有更新，已保留当前文字，请检查最新内容。")
            }
        }
    }

    func save(_ entries: [Entry]) throws {
        try queue.write { db in
            for entry in entries { try Self.write(entry, in: db) }
        }
    }

    func autosave(_ entry: Entry) async throws {
        try await queue.write { db in try Self.write(entry, in: db) }
    }

    func batches(in project: UUID) throws -> [ImportBatch] {
        try queue.read { db in
            try Data.fetchAll(db, sql: """
                SELECT b.data FROM batches b JOIN entries e ON b.source = e.id WHERE e.project = ?
                ORDER BY b.rowid DESC
                """, arguments: [project.uuidString])
                .map { try JSONDecoder().decode(ImportBatch.self, from: $0) }
        }
    }

    func save(_ batch: ImportBatch, updating: Bool = false) throws {
        try queue.write { db in
            guard batch.result == nil,
                  try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM entries WHERE id = ? AND project = ?)",
                                    arguments: [batch.snapshot.id.uuidString, batch.snapshot.projectID.uuidString]) == true else {
                throw UserError("无法保存候选，请检查来源和导入状态。")
            }
            // A delayed edit must never recreate a batch the user has abandoned.
            let sql = updating
                ? "UPDATE batches SET data = ? WHERE id = ? AND source = ? AND confirmed = 0"
                : "INSERT INTO batches(data, id, source) VALUES (?, ?, ?)"
            try db.execute(sql: sql, arguments: [try JSONEncoder().encode(batch), batch.id.uuidString, batch.snapshot.id.uuidString])
            guard db.changesCount == 1 else { throw UserError("这批候选已放弃或已导入。") }
        }
    }

    func abandon(_ batch: ImportBatch) throws {
        try queue.write { db in
            try db.execute(sql: "DELETE FROM batches WHERE id = ? AND confirmed = 0",
                           arguments: [batch.id.uuidString])
        }
    }

    @discardableResult
    func confirm(_ batch: ImportBatch, source: Entry, startingAt rank: Int) throws -> [UUID] {
        try queue.write { db in
            guard let stored = try Data.fetchOne(db, sql: "SELECT data FROM batches WHERE id = ? AND source = ?",
                                                arguments: [batch.id.uuidString, source.id.uuidString]) else {
                throw UserError("这批候选已不存在。")
            }
            let pending = try JSONDecoder().decode(ImportBatch.self, from: stored)
            guard pending.snapshot == batch.snapshot, pending.snapshot.projectID == source.projectID else {
                throw UserError("候选来源不一致，请重新打开。")
            }
            if let result = pending.result { return result }
            guard let data = try Data.fetchOne(db, sql: "SELECT data FROM entries WHERE id = ?", arguments: [source.id.uuidString]),
                  try JSONDecoder().decode(Entry.self, from: data) == source else {
                throw UserError("来源已更新，请重新核对原文。")
            }
            let tasks = try batch.entries(for: source, startingAt: source.group == nil ? rank : source.rank)
            if source.group != nil {
                // Keep the replacements together, in the original child's position.
                var next = source.rank + tasks.count
                let following = try Self.entries(in: source.projectID, db: db)
                    .filter { $0.id != source.id && $0.state == .todo && $0.rank >= source.rank }
                    .sorted { $0.rank < $1.rank }
                for var item in following {
                    if item.rank >= next { break }
                    item.rank = next
                    next += 1
                    item.revision += 1
                    try Self.write(item, in: db)
                }
            }
            var revised = source
            revised.splitState = source.state
            revised.revision += 1
            revised.updated = .now
            revised.state = source.state.isIdea ? .decomposed : (source.group == nil ? .group : .replaced)
            try Self.write(revised, in: db)
            for task in tasks { try Self.write(task, in: db) }
            var receipt = batch
            receipt.result = tasks.map(\.id)
            try db.execute(sql: "UPDATE batches SET data = ?, confirmed = 1 WHERE id = ?",
                           arguments: [try JSONEncoder().encode(receipt), batch.id.uuidString])
            return tasks.map(\.id)
        }
    }
}
