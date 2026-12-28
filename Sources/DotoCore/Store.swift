import Foundation

/// Everything doto remembers, in one SQLite file.
///
/// Deleting marks rows with a shared `deletion_id`, so a deletion can be undone as a unit.
/// `purgeDeleted` erases them for good.
public final class Store {
    let db: Database
    let now: () -> Date
    private let calendar: Calendar

    /// `existing` is for the connector: the file belongs to the app, so it is never created or migrated.
    public init(path: String, existing: Bool = false, now: @escaping () -> Date = Date.init, calendar: Calendar = .autoupdatingCurrent) throws {
        self.now = now
        self.calendar = calendar
        if existing, !FileManager.default.fileExists(atPath: path) { throw PlanError.notSetUp }
        db = try Database(path: path, create: !existing)
        // Before the pragmas below, which can write to the file.
        if !existing {
            try migrate()
        } else if try version() != Self.migrations.count {
            throw PlanError.differentVersion
        }
        // WAL survives a crash or a kill; secure_delete overwrites erased text with zeros.
        try db.script("PRAGMA journal_mode = WAL; PRAGMA synchronous = FULL; PRAGMA foreign_keys = ON; PRAGMA secure_delete = ON;")
    }

    // MARK: Schema

    private static let migrations = [
        """
        CREATE TABLE sessions (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            created_at REAL NOT NULL,
            deleted_at REAL,
            deletion_id TEXT
        );
        CREATE TABLE tasks (
            id TEXT PRIMARY KEY,
            session_id TEXT NOT NULL REFERENCES sessions(id),
            title TEXT NOT NULL,
            position REAL NOT NULL,
            created_at REAL NOT NULL,
            completed_at REAL,
            deleted_at REAL,
            deletion_id TEXT
        );
        CREATE INDEX tasks_order ON tasks(session_id, position);
        CREATE INDEX tasks_open ON tasks(session_id, position) WHERE completed_at IS NULL AND deleted_at IS NULL;
        CREATE INDEX tasks_done ON tasks(completed_at) WHERE completed_at IS NOT NULL;
        CREATE TABLE comments (
            id TEXT PRIMARY KEY,
            task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
            body TEXT NOT NULL,
            created_at REAL NOT NULL,
            deleted_at REAL,
            deletion_id TEXT
        );
        CREATE INDEX comments_task ON comments(task_id);
        CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        """,
    ]

    private func version() throws -> Int {
        try db.rows("PRAGMA user_version") { $0.int(0) }.first ?? 0
    }

    private func migrate() throws {
        let version = try version()
        guard version <= Self.migrations.count else {
            throw DatabaseError(message: "These tasks were saved by a newer version of doto.")
        }
        for (index, sql) in Self.migrations.enumerated().dropFirst(version) {
            try db.transaction { try db.script("\(sql) PRAGMA user_version = \(index + 1);") }
        }
    }

    // MARK: Sessions

    public func sessions() throws -> [Session] {
        try db.rows("""
            SELECT id, title,
                (SELECT count(*) FROM tasks WHERE session_id = s.id AND completed_at IS NULL AND deleted_at IS NULL),
                (SELECT count(*) FROM tasks WHERE session_id = s.id AND completed_at >= ?)
            FROM sessions s WHERE deleted_at IS NULL ORDER BY created_at, rowid
            """, .date(calendar.startOfDay(for: now()))) {
            Session(id: try $0.id(0), title: $0.text(1), openCount: $0.int(2), doneToday: $0.int(3))
        }
    }

    public func createSession(_ title: String) throws -> Session {
        let session = Session(id: UUID(), title: title)
        try db.run("INSERT INTO sessions (id, title, created_at) VALUES (?, ?, ?)", .id(session.id), .text(title), .date(now()))
        return session
    }

    public func renameSession(_ id: UUID, to title: String) throws {
        try change("UPDATE sessions SET title = ? WHERE id = ?", .text(title), .id(id))
    }

    /// Deletes the session and its open tasks. Checked tasks stay in History.
    public func deleteSession(_ id: UUID) throws -> Deletion {
        try delete { deletion in
            try db.run("UPDATE tasks SET deleted_at = ?, deletion_id = ? WHERE session_id = ? AND completed_at IS NULL AND deleted_at IS NULL", .date(now()), deletion, .id(id))
            try change("UPDATE sessions SET deleted_at = ?, deletion_id = ? WHERE id = ? AND deleted_at IS NULL", .date(now()), deletion, .id(id))
        }
    }

    // MARK: Tasks

    /// Open tasks in order. `alsoShowing` adds tasks that were just checked and are still on screen.
    public func openTasks(in session: UUID, alsoShowing justChecked: some Sequence<UUID> = []) throws -> [TaskItem] {
        let extra = justChecked.map { "'\($0.uuidString)'" }.joined(separator: ",")
        let isShown = extra.isEmpty ? "completed_at IS NULL" : "(completed_at IS NULL OR id IN (\(extra)))"
        let tasks = try db.rows("""
            SELECT id, session_id, title, completed_at FROM tasks
            WHERE session_id = ? AND deleted_at IS NULL AND \(isShown) ORDER BY position, rowid
            """, .id(session), read: Self.task)
        let comments = try db.rows("""
            SELECT task_id, id, body FROM comments
            WHERE deleted_at IS NULL AND task_id IN (SELECT id FROM tasks WHERE session_id = ? AND deleted_at IS NULL AND \(isShown))
            ORDER BY created_at, rowid
            """, .id(session), read: Self.comment)
        return Self.attach(comments, to: tasks)
    }

    public func addTasks(_ titles: [String], to session: UUID) throws {
        try db.transaction {
            for title in titles {
                try db.run("""
                    INSERT INTO tasks (id, session_id, title, position, created_at)
                    VALUES (?, ?, ?, (SELECT coalesce(max(position), 0) + 1 FROM tasks WHERE session_id = ?2), ?)
                    """, .id(UUID()), .id(session), .text(title), .date(now()))
            }
        }
    }

    public func renameTask(_ id: UUID, to title: String) throws {
        try change("UPDATE tasks SET title = ? WHERE id = ?", .text(title), .id(id))
    }

    public func setTask(_ id: UUID, done: Bool) throws {
        try change("UPDATE tasks SET completed_at = ? WHERE id = ?", .date(done ? now() : nil), .id(id))
    }

    /// Puts an open task right after another one of its session, or first. Named by id, not by place:
    /// Claude may have added tasks that are not on screen yet.
    public func moveTask(_ id: UUID, after previous: UUID?) throws {
        try db.transaction {
            let siblings = try db.rows("""
                SELECT id, position FROM tasks
                WHERE session_id = (SELECT session_id FROM tasks WHERE id = ?) AND completed_at IS NULL AND deleted_at IS NULL
                ORDER BY position, rowid
                """, .id(id)) { (id: try $0.id(0), position: $0.real(1)) }
            var order = siblings.map(\.id)
            guard let from = order.firstIndex(of: id) else { throw DatabaseError(message: "That task no longer exists.") }
            order.remove(at: from)
            order.insert(id, at: previous.flatMap(order.firstIndex).map { $0 + 1 } ?? 0)
            // Reuse the same positions, so checked tasks still return to where they were.
            for (sibling, slot) in zip(order, siblings) {
                try db.run("UPDATE tasks SET position = ? WHERE id = ?", .real(slot.position), .id(sibling))
            }
        }
    }

    public func deleteTask(_ id: UUID) throws -> Deletion {
        try delete { try change("UPDATE tasks SET deleted_at = ?, deletion_id = ? WHERE id = ? AND deleted_at IS NULL", .date(now()), $0, .id(id)) }
    }

    // MARK: Comments

    public func addComment(_ body: String, to task: UUID) throws {
        try db.run("INSERT INTO comments (id, task_id, body, created_at) VALUES (?, ?, ?, ?)", .id(UUID()), .id(task), .text(body), .date(now()))
    }

    public func editComment(_ id: UUID, to body: String) throws {
        try change("UPDATE comments SET body = ? WHERE id = ?", .text(body), .id(id))
    }

    public func deleteComment(_ id: UUID) throws -> Deletion {
        try delete { try change("UPDATE comments SET deleted_at = ?, deletion_id = ? WHERE id = ? AND deleted_at IS NULL", .date(now()), $0, .id(id)) }
    }

    // MARK: History

    public func history() throws -> [HistoryEntry] {
        var titles: [UUID: String] = [:]
        for (id, title) in try db.rows("SELECT id, title FROM sessions", read: { (try $0.id(0), $0.text(1)) }) { titles[id] = title }
        let tasks = try db.rows("""
            SELECT id, session_id, title, completed_at FROM tasks
            WHERE completed_at IS NOT NULL AND deleted_at IS NULL ORDER BY completed_at DESC, rowid DESC
            """, read: Self.task)
        let comments = try db.rows("SELECT task_id, id, body FROM comments WHERE deleted_at IS NULL ORDER BY created_at, rowid", read: Self.comment)
        return Self.attach(comments, to: tasks).map { HistoryEntry(task: $0, sessionTitle: titles[$0.sessionID] ?? "", completedAt: $0.completedAt ?? .distantPast) }
    }

    public func clearHistory() throws -> Deletion {
        try delete { try db.run("UPDATE tasks SET deleted_at = ?, deletion_id = ? WHERE completed_at IS NOT NULL AND deleted_at IS NULL", .date(now()), $0) }
    }

    /// Reopens a checked task where it was, bringing its session back if that was deleted.
    public func recoverTask(_ id: UUID) throws {
        try db.transaction {
            try change("UPDATE tasks SET completed_at = NULL WHERE id = ?", .id(id))
            try db.run("UPDATE sessions SET deleted_at = NULL, deletion_id = NULL WHERE id = (SELECT session_id FROM tasks WHERE id = ?)", .id(id))
        }
    }

    // MARK: Undo and erase

    public func undo(_ deletion: Deletion) throws {
        try db.transaction {
            for table in ["sessions", "tasks", "comments"] {
                try db.run("UPDATE \(table) SET deleted_at = NULL, deletion_id = NULL WHERE deletion_id = ?", .id(deletion.id))
            }
        }
    }

    /// Erases everything deleted before `date` from the disk.
    public func purgeDeleted(before date: Date) throws {
        var erased = 0
        try db.transaction {
            try db.run("DELETE FROM comments WHERE deleted_at < ?", .date(date))
            erased += db.changes
            try db.run("DELETE FROM tasks WHERE deleted_at < ?", .date(date))
            erased += db.changes
            // A deleted session's title is still needed while History shows tasks from it.
            try db.run("DELETE FROM sessions WHERE deleted_at < ? AND NOT EXISTS (SELECT 1 FROM tasks WHERE session_id = sessions.id)", .date(date))
            erased += db.changes
        }
        // Runs each time the panel opens, and usually has nothing to do.
        guard erased > 0 else { return }
        // The write-ahead log still holds the old pages until it is folded in and emptied.
        try db.script("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    // MARK: Settings

    public func setting(_ key: String) throws -> String? {
        try db.rows("SELECT value FROM settings WHERE key = ?", .text(key)) { $0.text(0) }.first
    }

    public func setSetting(_ key: String, to value: String) throws {
        try db.run("INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value", .text(key), .text(value))
    }

    // MARK: Helpers

    private static func task(_ row: Database.Row) throws -> TaskItem {
        TaskItem(id: try row.id(0), sessionID: try row.id(1), title: row.text(2), completedAt: row.date(3), comments: [])
    }

    private static func comment(_ row: Database.Row) throws -> (task: UUID, comment: Comment) {
        (try row.id(0), Comment(id: try row.id(1), body: row.text(2)))
    }

    private static func attach(_ comments: [(task: UUID, comment: Comment)], to tasks: [TaskItem]) -> [TaskItem] {
        let byTask = Dictionary(grouping: comments, by: \.task)
        return tasks.map { task in
            var task = task
            task.comments = byTask[task.id]?.map(\.comment) ?? []
            return task
        }
    }

    private func delete(_ work: (Database.Value) throws -> Void) throws -> Deletion {
        let deletion = Deletion(id: UUID())
        try db.transaction { try work(.id(deletion.id)) }
        return deletion
    }

    /// Runs an update that must touch a row, so a write to something that is gone is an error, not silence.
    private func change(_ sql: String, _ values: Database.Value...) throws {
        try db.run(sql, values)
        guard db.changes > 0 else { throw DatabaseError(message: "That item no longer exists.") }
    }
}
