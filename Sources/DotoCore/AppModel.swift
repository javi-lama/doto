import Foundation
import Observation

public struct Toast: Equatable, Sendable, Identifiable {
    public let id = UUID()
    public var message: String
    public var canUndo = false
    public var isError = false
}

/// What the views show and do. Every action writes to the store first, then reloads from it,
/// so the screen can never show something that was not saved.
@MainActor @Observable public final class AppModel {
    public enum Screen: Equatable, Sendable { case sessions, tasks, history }

    public enum Editing: Hashable, Sendable {
        case session(UUID), task(UUID), comment(UUID)
    }

    public private(set) var screen: Screen = .sessions
    public private(set) var sessions: [Session] = []
    /// Open tasks of the current session, plus any checked a moment ago.
    public private(set) var tasks: [TaskItem] = []
    public private(set) var history: [HistoryDay] = []
    public private(set) var toast: Toast?
    /// Goes up each time adding or undoing puts a task at the end of the list. Claude's tasks do not count.
    public private(set) var appendedByUser = 0
    /// The latest tasks Claude added while the panel was closed. The list then starts over, from its top.
    public private(set) var arrivals: Set<UUID> = []

    /// The row showing its comments.
    public private(set) var expandedTask: UUID?
    public private(set) var editing: Editing?
    /// While a row is being dragged, no other row comes or goes.
    public private(set) var isReordering = false
    public var editingText = ""

    // Unsent text outlives the panel closing.
    public var sessionDraft = ""
    public var commentDrafts: [UUID: String] = [:]
    private var taskDrafts: [UUID: String] = [:]

    private var currentID: UUID?
    /// What the field held when the edit in progress began.
    private var textBeforeEditing = ""
    private var historyOrigin: Screen = .tasks
    private var undoStack: [Deletion] = []
    /// Just-checked tasks still on screen, each with the number of the click that checked it.
    private var settling: [UUID: Int] = [:]
    private var clicks = 0
    /// The tasks the user had seen when the panel closed. Nothing while it is open.
    @ObservationIgnored private var seen: Set<UUID>?

    @ObservationIgnored private let store: Store
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let after: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void

    private static let settleTime: TimeInterval = 1.1
    private static let toastTime: TimeInterval = 8
    private static let keepDeleted: TimeInterval = 86_400

    public init(
        store: Store,
        now: @escaping () -> Date = Date.init,
        calendar: Calendar = .autoupdatingCurrent,
        after: @escaping @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void = AppModel.wait
    ) {
        self.store = store
        self.now = now
        self.calendar = calendar
        self.after = after
        perform {
            if try store.setting("started") == nil {
                _ = try store.createSession("My tasks")
                try store.setSetting("started", to: "yes")
            }
            let sessions = try store.sessions()
            let last = try store.setting("currentSession").flatMap(UUID.init)
            currentID = (sessions.first { $0.id == last } ?? sessions.first)?.id
        }
        screen = currentID == nil ? .sessions : .tasks
        reload()
        seen = Set(tasks.map(\.id))
    }

    public static func wait(_ seconds: TimeInterval, then work: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            work()
        }
    }

    public var current: Session? { sessions.first { $0.id == currentID } }

    public var taskDraft: String {
        get { currentID.flatMap { taskDrafts[$0] } ?? "" }
        set { if let currentID { taskDrafts[currentID] = newValue } }
    }

    // MARK: Panel

    /// Claude may have saved tasks since the ring was last on screen.
    public func ringWillShow() { reloadWhileClosed() }

    public func panelWillOpen() {
        perform { try store.purgeDeleted(before: now().addingTimeInterval(-Self.keepDeleted)) }
        reloadWhileClosed()
        seen = nil
    }

    private func reloadWhileClosed() {
        reload()
        // Already open: what is new came in before the user's eyes.
        guard let seen else { return }
        let new = Set(tasks.map(\.id)).subtracting(seen)
        if !new.isEmpty { arrivals = new }
    }

    public func panelDidClose() {
        // Before anything reloads. Tasks that arrive from here on have not been seen.
        seen = Set(tasks.map(\.id))
        commitEditing()
        isReordering = false
        settling = [:]
        reload()
    }

    // MARK: Moving around

    public func open(_ session: Session) {
        commitEditing()
        settling = [:]
        expandedTask = nil
        if currentID != session.id { arrivals = [] }
        currentID = session.id
        screen = .tasks
        perform { try store.setSetting("currentSession", to: session.id.uuidString) }
        reload()
    }

    public func showSessions() {
        commitEditing()
        screen = .sessions
        reload()
    }

    public func showHistory() {
        commitEditing()
        if screen != .history { historyOrigin = screen }
        screen = .history
        reload()
    }

    public func back() {
        commitEditing()
        switch screen {
        case .history: screen = historyOrigin == .tasks && current != nil ? .tasks : .sessions
        case .tasks, .sessions: screen = .sessions
        }
        reload()
    }

    // MARK: Sessions

    public func submitSession() {
        let title = Self.oneLine(sessionDraft)
        guard !title.isEmpty else { return }
        var created: Session?
        perform { created = try store.createSession(title) }
        guard let created else { return }
        sessionDraft = ""
        open(created)
    }

    public func deleteSession(_ id: UUID) {
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        delete("Deleted “\(session.title)”", droppingEdit: editing == .session(id)) { try store.deleteSession(id) }
    }

    // MARK: Tasks

    public func submitTask() {
        let titles = TaskInput.titles(from: taskDraft)
        guard let currentID, !titles.isEmpty else { return }
        let saved = perform { try store.addTasks(titles, to: currentID) }
        if saved { taskDraft = "" }
        reload()
        if saved { appendedByUser += 1 }
    }

    public func toggle(_ task: TaskItem) {
        let id = task.id
        if editing != nil { commitEditing() }
        // Its text could not be saved. Ticked, the row would leave and take it out of sight.
        guard editing != .task(id), !task.comments.contains(where: { editing == .comment($0.id) }) else { return }
        let done = !task.isDone
        guard perform({ try store.setTask(id, done: done) }) else { return reload() }
        clicks += 1
        if done {
            let click = clicks
            settling[id] = click
            if expandedTask == id { expandedTask = nil }
            after(Self.settleTime) { [weak self] in
                guard let self, settling[id] == click else { return }
                // Rows must not shift under a drag; the drop clears them instead.
                guard !isReordering else { return }
                settling[id] = nil
                reload()
            }
        } else {
            settling[id] = nil
        }
        reload()
    }

    public func beginReordering() { isReordering = true }

    /// Puts a task at `index` as counted on screen, where just-checked rows still take up a place.
    public func endReordering(_ id: UUID, at index: Int) {
        let above = tasks.filter { $0.id != id }.prefix(index).last { !$0.isDone }?.id
        isReordering = false
        settling = [:]
        perform { try store.moveTask(id, after: above) }
        reload()
    }

    public func deleteTask(_ id: UUID) {
        let comments = tasks.first { $0.id == id }?.comments ?? []
        let isEdited = editing == .task(id) || comments.contains { editing == .comment($0.id) }
        if !isEdited { commitEditing() }
        delete("Task deleted", droppingEdit: isEdited) { try store.deleteTask(id) }
    }

    public func expand(_ id: UUID?) {
        guard id != expandedTask else { return }
        commitEditing()
        expandedTask = id
    }

    // MARK: Comments

    public func submitComment(to task: UUID) {
        let body = (commentDrafts[task] ?? "").trimmingCharacters(in: TaskInput.blank)
        guard !body.isEmpty else { return }
        if perform({ try store.addComment(body, to: task) }) { commentDrafts[task] = nil }
        reload()
    }

    public func deleteComment(_ id: UUID) {
        delete("Comment deleted", droppingEdit: editing == .comment(id)) { try store.deleteComment(id) }
    }

    // MARK: Editing in place

    /// Opens a row to edit its title. The title comes from the list as it is after saving the last edit:
    /// the row on screen may still show the one before.
    public func editTask(_ id: UUID) {
        if editing != .task(id) { commitEditing() }
        guard editing == nil || editing == .task(id), let task = tasks.first(where: { $0.id == id }) else { return }
        expandedTask = id
        beginEditing(.task(id), text: task.title)
    }

    public func beginEditing(_ target: Editing, text: String) {
        guard editing != target else { return }
        commitEditing()
        guard editing == nil else { return }
        editing = target
        editingText = text
        textBeforeEditing = text
    }

    /// Saves the edit in progress. An empty title is treated as a change of mind.
    /// Text left as it was is not written, or it would undo a change Claude saved in the meantime.
    /// If saving fails the edit stays open, so that nothing typed is lost.
    public func commitEditing() {
        guard let target = editing else { return }
        let text = editingText
        let title = Self.oneLine(text)
        let isUnchanged = text == textBeforeEditing || title.isEmpty
        let isSaved = isUnchanged || perform {
            switch target {
            case .session(let id): try store.renameSession(id, to: title)
            case .task(let id): try store.renameTask(id, to: title)
            case .comment(let id): try store.editComment(id, to: text.trimmingCharacters(in: TaskInput.blank))
            }
        }
        if isSaved { cancelEditing() }
        if isSaved, !isUnchanged, toast?.isError == true { toast = nil }
        reload()
    }

    public func cancelEditing() {
        editing = nil
        editingText = ""
    }

    // MARK: History

    public func recover(_ id: UUID) {
        perform { try store.recoverTask(id) }
        reload()
    }

    public func deleteFromHistory(_ id: UUID) {
        delete("Task deleted") { try store.deleteTask(id) }
    }

    public func clearHistory() {
        delete("History cleared") { try store.clearHistory() }
    }

    // MARK: Undo

    public func undo() {
        guard let deletion = undoStack.last else { return }
        // First take in what Claude saved, so that it is not counted as brought back.
        reload()
        let before = Set(tasks.map(\.id))
        guard perform({ try store.undo(deletion) }) else {
            toast?.canUndo = true
            return
        }
        undoStack.removeLast()
        toast = nil
        reload()
        if let last = tasks.last, !before.contains(last.id) { appendedByUser += 1 }
    }

    /// The edit goes with its item, but only once that is really deleted.
    private func delete(_ message: String, droppingEdit: Bool = false, _ work: () throws -> Deletion) {
        var deletion: Deletion?
        perform { deletion = try work() }
        if let deletion {
            if droppingEdit { cancelEditing() }
            undoStack.append(deletion)
            show(Toast(message: message, canUndo: true))
        }
        reload()
    }

    // MARK: Helpers

    private func show(_ new: Toast) {
        toast = new
        after(Self.toastTime) { [weak self] in
            if self?.toast?.id == new.id { self?.toast = nil }
        }
    }

    @discardableResult
    private func perform(_ work: () throws -> Void) -> Bool {
        do {
            try work()
            return true
        } catch {
            show(Toast(message: "Not saved. \(error.localizedDescription)", isError: true))
            return false
        }
    }

    private func reload() {
        perform {
            sessions = try store.sessions()
            if current == nil { currentID = nil }
            if currentID == nil, screen == .tasks { screen = .sessions }
            tasks = try currentID.map { try store.openTasks(in: $0, alsoShowing: settling.keys) } ?? []
            if !tasks.contains(where: { $0.id == expandedTask }) { expandedTask = nil }
            if screen == .history {
                let days = Dictionary(grouping: try store.history()) { calendar.startOfDay(for: $0.completedAt) }
                history = days.map { HistoryDay(day: $0.key, entries: $0.value) }.sorted { $0.day > $1.day }
            }
        }
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: TaskInput.blank)
    }
}
