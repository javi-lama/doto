import Foundation

public struct Session: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var openCount: Int
    /// Tasks checked since midnight, so progress restarts with each day's work.
    public var doneToday: Int

    public init(id: UUID, title: String, openCount: Int = 0, doneToday: Int = 0) {
        self.id = id
        self.title = title
        self.openCount = openCount
        self.doneToday = doneToday
    }

    /// Share of today's work that is done, from 0 to 1.
    public var progress: Double {
        let total = openCount + doneToday
        return total == 0 ? 0 : Double(doneToday) / Double(total)
    }
}

public struct Comment: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var body: String
}

public struct TaskItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let sessionID: UUID
    public var title: String
    public var completedAt: Date?
    public var comments: [Comment]

    public var isDone: Bool { completedAt != nil }
}

public struct HistoryEntry: Identifiable, Equatable, Sendable {
    public var task: TaskItem
    public var sessionTitle: String
    public var completedAt: Date

    public var id: UUID { task.id }
}

public struct HistoryDay: Identifiable, Equatable, Sendable {
    public var day: Date
    public var entries: [HistoryEntry]

    public var id: Date { day }
}

/// Handle to something just deleted, so it can be brought back.
public struct Deletion: Equatable, Sendable {
    let id: UUID
}
