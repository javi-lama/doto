import CryptoKit
import Foundation

/// Reading and planning a whole session, for the connector. The app may be writing to the same file,
/// so each method is one transaction, and a refused plan changes nothing.
extension Store {
    public func snapshot(of session: UUID) throws -> SessionSnapshot {
        try db.transaction { try read(session) }
    }

    public func createSession(_ title: String, with tasks: [NewTask]) throws -> SessionSnapshot {
        try db.transaction {
            let title = try Self.validTitle(title)
            if let existing = try sessions().first(where: { Self.sameTitleKey($0.title) == Self.sameTitleKey(title) }) {
                throw PlanError.sessionExists(existing.id)
            }
            guard !tasks.isEmpty else { throw PlanError.noTasks }
            let plan = try Self.validPlan(tasks.map(PlannedTask.new), for: [])
            let session = try createSession(title)
            try write(plan, to: session.id)
            return try read(session.id)
        }
    }

    /// Gives the session the order in `plan`, which must name every open task once.
    /// `revision` comes from the snapshot the plan was made from. If the user changed a task since, theirs stands.
    public func update(_ session: UUID, from revision: String, to plan: [PlannedTask]) throws -> SessionSnapshot {
        try db.transaction {
            let current = try read(session)
            guard current.revision == revision else { throw PlanError.outdated }
            try write(Self.validPlan(plan, for: current.open), to: session)
            return try read(session)
        }
    }

    // MARK: Inside a transaction

    private func read(_ session: UUID) throws -> SessionSnapshot {
        guard let title = try db.rows("SELECT title FROM sessions WHERE id = ? AND deleted_at IS NULL", .id(session), read: { $0.text(0) }).first else {
            throw PlanError.noSuchSession
        }
        let open = try openTasks(in: session)
        let checked = try db.rows("""
            SELECT title FROM tasks WHERE session_id = ? AND completed_at IS NOT NULL AND deleted_at IS NULL
            ORDER BY completed_at DESC, rowid DESC LIMIT 50
            """, .id(session)) { $0.text(0) }
        return SessionSnapshot(id: session, title: title, open: open, checked: checked, revision: try Self.revision(of: open))
    }

    /// Saves a plan that has passed `validPlan`.
    private func write(_ plan: [PlannedTask], to session: UUID) throws {
        let rows = try db.rows("""
            SELECT id, title, position, completed_at IS NULL AND deleted_at IS NULL FROM tasks
            WHERE session_id = ? ORDER BY position, rowid
            """, .id(session)) { (id: try $0.id(0), title: $0.text(1), position: $0.real(2), isOpen: $0.int(3) == 1) }

        // Checked and deleted tasks stay where they are, so one that comes back returns to its place.
        // Each open slot takes the plan's next existing task, with the new ones that come before it.
        var order: [PlannedTask] = []
        var rest = plan[...]
        for row in rows {
            guard row.isOpen else { order.append(.existing(row.id, rewording: nil)); continue }
            while let next = rest.popFirst() {
                order.append(next)
                if case .existing = next { break }
            }
        }
        order += rest

        // Whole numbers for every row: fractions between neighbours run out after about 50 insertions.
        let old = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        for (index, entry) in order.enumerated() {
            let position = Double(index + 1)
            switch entry {
            case .existing(let id, let rewording):
                guard let row = old[id] else { throw PlanError.unknownTask(id.uuidString) }
                if row.position != position { try db.run("UPDATE tasks SET position = ? WHERE id = ?", .real(position), .id(id)) }
                if let rewording {
                    try addComment("Was: \(row.title)", to: id)
                    try renameTask(id, to: rewording)
                }
            case .new(let task):
                let id = UUID()
                try db.run("INSERT INTO tasks (id, session_id, title, position, created_at) VALUES (?, ?, ?, ?, ?)", .id(id), .id(session), .text(task.title), .real(position), .date(now()))
                if let comment = task.comment { try addComment(comment, to: id) }
            }
        }
    }

    // MARK: Rules

    /// The plan as it will be saved: titles and comments trimmed, and rewordings that change nothing left out.
    private static func validPlan(_ plan: [PlannedTask], for open: [TaskItem]) throws -> [PlannedTask] {
        let current = Dictionary(uniqueKeysWithValues: open.map { ($0.id, $0.title) })
        var named: Set<UUID> = [], taken: Set<String> = [], added: [String] = []
        let result: [PlannedTask] = try plan.map { entry in
            switch entry {
            case .existing(let id, let rewording):
                guard let title = current[id] else { throw PlanError.unknownTask(id.uuidString) }
                guard named.insert(id).inserted else { throw PlanError.repeated(title) }
                // The user's own title may break the limits, so it is not checked when it comes back as it was.
                let isChanged = rewording.map { trimmed($0) != trimmed(title) } ?? false
                let new = isChanged ? try rewording.map(validTitle) : nil
                taken.insert(sameTitleKey(new ?? title))
                return .existing(id, rewording: new)
            case .new(let task):
                let title = try validTitle(task.title)
                added.append(title)
                // SQLite would cut the text at a NUL.
                let comment = trimmed(task.comment?.replacingOccurrences(of: "\0", with: "") ?? "")
                return .new(NewTask(title: title, comment: comment.isEmpty ? nil : comment))
            }
        }
        let missing = open.filter { !named.contains($0.id) }
        guard missing.isEmpty else { throw PlanError.missing(missing.map(\.title)) }
        guard added.count <= PlanLimit.newTasks else { throw PlanError.tooMany(added.count) }
        // Only new tasks are compared: the user may have two tasks with the same name.
        for title in added {
            guard taken.insert(sameTitleKey(title)).inserted else { throw PlanError.duplicate(title) }
        }
        return result
    }

    private static func validTitle(_ title: String) throws -> String {
        let title = trimmed(title)
        // SQLite would cut the text at a NUL, and could save an empty title.
        let isOneLine = !title.contains { $0.isNewline || $0 == "\0" }
        guard !title.isEmpty, title.count <= PlanLimit.titleLength, isOneLine else { throw PlanError.badTitle(title) }
        return title
    }

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Equal for titles that differ only in case and spacing. Accents count: "te" and "té" are different words.
    private static func sameTitleKey(_ title: String) -> String {
        title.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    /// The same in every process, unlike Swift's own hashes: Claude may read in one and update in the next.
    private static func revision(of open: [TaskItem]) throws -> String {
        let json = try JSONEncoder().encode(open.map { [$0.id.uuidString, $0.title] })
        return SHA256.hash(data: json).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
