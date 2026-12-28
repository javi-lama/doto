import Foundation

/// Limits on what Claude writes. The user's own tasks are never held to them.
enum PlanLimit {
    static let titleLength = 120
    static let newTasks = 20
}

public struct NewTask: Equatable, Sendable {
    public var title: String
    public var comment: String?
}

/// One line of a session's new order.
public enum PlannedTask: Equatable, Sendable {
    case existing(UUID, rewording: String?)
    case new(NewTask)
}

/// A session as Claude reads it.
public struct SessionSnapshot: Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var open: [TaskItem]
    /// Titles of the last checked tasks, newest first, so finished work is not planned again.
    public var checked: [String]
    /// Changes whenever the open tasks do, so an update based on an old reading can be refused.
    public var revision: String
}

/// Why a planned session was refused. Claude reads these, so each says what to do next where it can.
public enum PlanError: Error, Equatable, LocalizedError {
    case notSetUp
    case differentVersion
    case noSuchSession
    case sessionExists(UUID)
    case outdated
    case missing([String])
    case repeated(String)
    case unknownTask(String)
    case duplicate(String)
    case badTitle(String)
    case tooMany(Int)
    case noTasks

    public var errorDescription: String? {
        switch self {
        case .notSetUp: "doto has no tasks on this Mac yet. Open doto once, then try again."
        case .differentVersion: "doto and its connector are different versions. Run scripts/install.sh, then restart Claude."
        case .noSuchSession: "That session no longer exists. Call start_export again."
        case .sessionExists(let id): "A session with that name exists, with id \(id.uuidString). Read it and use update_session."
        case .outdated: "The session changed since it was read. Nothing was saved. Read it again, plan again, and show the user the new list."
        case .missing(let titles): "Every open task must be in the list. Missing: \(titles.joined(separator: ", "))."
        case .repeated(let title): "“\(title)” is in the list twice."
        case .unknownTask(let id): "No open task in this session has the id \(id)."
        case .duplicate(let title): "“\(title)” is already in this session. Leave it out."
        case .badTitle(let title): "A title must be one line of 1 to \(PlanLimit.titleLength) characters. This one is not: “\(title.prefix(60))”."
        case .tooMany(let count): "At most \(PlanLimit.newTasks) new tasks at a time, not \(count)."
        case .noTasks: "A new session needs at least one task."
        }
    }
}
