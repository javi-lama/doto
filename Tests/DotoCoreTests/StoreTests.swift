import Foundation
import SQLite3
import Testing
@testable import DotoCore

/// A real database file in its own folder, with a clock the test controls.
final class Fixture {
    let folder: URL
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    private(set) var store: Store!
    var path: String { folder.appending(path: "doto.sqlite").path }

    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Lima")!
        return c
    }()

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "doto-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try reopen()
    }

    func reopen() throws {
        store = nil
        store = try Store(path: path, now: { [unowned self] in now }, calendar: Self.calendar)
    }

    /// Reads the file through a second connection, bypassing the store.
    func rawCount(_ sql: String) -> Int {
        var db: OpaquePointer?, statement: OpaquePointer?
        defer { sqlite3_finalize(statement); sqlite3_close(db) }
        guard sqlite3_open(path, &db) == SQLITE_OK, sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, sqlite3_step(statement) == SQLITE_ROW else { return -1 }
        return Int(sqlite3_column_int64(statement, 0))
    }

    func rawExecute(_ sql: String) {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        #expect(sqlite3_open(path, &db) == SQLITE_OK && sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }
}

@Suite struct TaskInputTests {
    @Test(arguments: [
        ("Ver TRSS", ["Ver TRSS"]),
        ("  padded \n", ["padded"]),
        ("   \n \t ", []),
        ("- one\n* two\n• three", ["one", "two", "three"]),
        ("1. uno\n2) dos\n10. diez", ["uno", "dos", "diez"]),
        ("[ ] a\n[x] b\n- [ ] c", ["a", "b", "c"]),
        ("one\r\n\r\ntwo", ["one", "two"]),
        // A single line is taken literally: a leading number may be part of the task.
        ("3. artículo de la ley", ["3. artículo de la ley"]),
        ("12 patients to call\n2.5 mg check", ["12 patients to call", "2.5 mg check"]),
        ("-", ["-"]),
    ]) func splitsPastedText(text: String, expected: [String]) {
        #expect(TaskInput.titles(from: text) == expected)
    }
}

@Suite struct StoreTests {
    let f: Fixture
    init() throws { f = try Fixture() }
    private var store: Store { f.store }
    private func titles(_ s: Session) throws -> [String] { try store.openTasks(in: s.id).map(\.title) }

    @Test func everythingSurvivesReopening() throws {
        let s = try store.createSession("TB questionnaires")
        try store.addTasks(["Conseguir PHQ-9 — Perú", "O'Brien; DROP TABLE tasks;--", "👩🏽‍⚕️ ítem 12"], to: s.id)
        let first = try store.openTasks(in: s.id)[0]
        try store.addComment("versión validada", to: first.id)
        try store.setSetting("k", to: "v")
        try f.reopen()
        #expect(try store.sessions().map(\.title) == ["TB questionnaires"])
        #expect(try titles(s) == ["Conseguir PHQ-9 — Perú", "O'Brien; DROP TABLE tasks;--", "👩🏽‍⚕️ ítem 12"])
        #expect(try store.openTasks(in: s.id)[0].comments.map(\.body) == ["versión validada"])
        #expect(try store.setting("k") == "v")
    }

    @Test func openingAnExistingFileNeverCreatesOne() {
        let path = f.folder.appending(path: "none.sqlite").path
        #expect(throws: PlanError.notSetUp) { _ = try Store(path: path, existing: true) }
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test(arguments: [0, 99]) func openingAnExistingFileNeverMigratesIt(version: Int) {
        f.rawExecute("PRAGMA user_version = \(version)")
        #expect(throws: PlanError.differentVersion) { _ = try Store(path: f.path, existing: true) }
        #expect(f.rawCount("PRAGMA user_version") == version)
    }

    @Test func openingAnExistingFileReadsWhatTheAppSaved() throws {
        let s = try store.createSession("from the app")
        #expect(try Store(path: f.path, existing: true).sessions().map(\.id) == [s.id])
    }

    @Test func newTasksGoLastEvenAfterReordering() throws {
        let s = try store.createSession("s")
        try store.addTasks(["a", "b", "c"], to: s.id)
        try store.moveTask(try store.openTasks(in: s.id)[2].id, after: nil)
        try store.addTasks(["d"], to: s.id)
        #expect(try titles(s) == ["c", "a", "b", "d"])
    }

    @Test(arguments: [(0, 2, "bcad"), (3, nil, "dabc"), (1, 0, "abcd"), (0, 3, "bcda"), (3, 0, "adbc"), (0, nil, "abcd")])
    func movingATask(from: Int, after previous: Int?, expected: String) throws {
        let s = try store.createSession("s")
        try store.addTasks(["a", "b", "c", "d"], to: s.id)
        let ids = try store.openTasks(in: s.id).map(\.id)
        try store.moveTask(ids[from], after: previous.map { ids[$0] })
        #expect(try titles(s).joined() == expected)
    }

    /// doto runs for weeks, so it has to notice when the Mac travels. A task done at 10:30 UTC
    /// is still today on Kiritimati, whose day began at 10:00 UTC, and yesterday in Pago Pago, where it begins at 11:00.
    @Test func todayFollowsTheTimeZone() throws {
        let home = NSTimeZone.default
        defer { NSTimeZone.default = home }
        NSTimeZone.default = try #require(TimeZone(identifier: "Pacific/Kiritimati"))
        var now = Date(timeIntervalSince1970: 1_799_922_600)
        let store = try Store(path: f.folder.appending(path: "travel.sqlite").path, now: { now })
        let s = try store.createSession("s")
        try store.addTasks(["a"], to: s.id)
        try store.setTask(try store.openTasks(in: s.id)[0].id, done: true)
        now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(try store.sessions()[0].doneToday == 1)
        NSTimeZone.default = try #require(TimeZone(identifier: "Pacific/Pago_Pago"))
        #expect(try store.sessions()[0].doneToday == 0)
    }

    @Test func checkingMovesATaskToHistoryAndRecoveringBringsItBackInPlace() throws {
        let s = try store.createSession("Block")
        try store.addTasks(["a", "b", "c"], to: s.id)
        let b = try store.openTasks(in: s.id)[1]
        try store.addComment("note", to: b.id)
        try store.setTask(b.id, done: true)
        #expect(try titles(s) == ["a", "c"])
        let entry = try #require(try store.history().first)
        #expect(entry.task.title == "b" && entry.sessionTitle == "Block" && entry.completedAt == f.now)
        #expect(entry.task.comments.map(\.body) == ["note"])
        try store.recoverTask(b.id)
        #expect(try titles(s) == ["a", "b", "c"])
        #expect(try store.history().isEmpty)
    }

    @Test func historyIsNewestFirst() throws {
        let s = try store.createSession("s")
        try store.addTasks(["a", "b", "c"], to: s.id)
        for task in try store.openTasks(in: s.id) { f.now += 60; try store.setTask(task.id, done: true) }
        #expect(try store.history().map(\.task.title) == ["c", "b", "a"])
    }

    @Test func doneTodayRestartsAtLocalMidnight() throws {
        // 23:30 in Lima is already the next day in UTC.
        f.now = Fixture.calendar.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 23, minute: 30))!
        let s = try store.createSession("s")
        try store.addTasks(["a", "b"], to: s.id)
        try store.setTask(try store.openTasks(in: s.id)[0].id, done: true)
        #expect(try store.sessions()[0].doneToday == 1)
        #expect(try store.sessions()[0].openCount == 1)
        f.now += 3600
        #expect(try store.sessions()[0].doneToday == 0)
    }

    @Test func deletingATaskCanBeUndone() throws {
        let s = try store.createSession("s")
        try store.addTasks(["a", "b"], to: s.id)
        let a = try store.openTasks(in: s.id)[0]
        try store.addComment("keep me", to: a.id)
        let deletion = try store.deleteTask(a.id)
        #expect(try titles(s) == ["b"])
        #expect(try store.sessions()[0].openCount == 1)
        try store.undo(deletion)
        #expect(try titles(s) == ["a", "b"])
        #expect(try store.openTasks(in: s.id)[0].comments.map(\.body) == ["keep me"])
    }

    @Test func undoRestoresOnlyItsOwnDeletion() throws {
        let s = try store.createSession("s")
        try store.addTasks(["a", "b"], to: s.id)
        let tasks = try store.openTasks(in: s.id)
        _ = try store.deleteTask(tasks[0].id)
        let session = try store.deleteSession(s.id)
        try store.undo(session)
        #expect(try titles(s) == ["b"])
    }

    @Test func deletingASessionKeepsItsCheckedTasksInHistory() throws {
        let s = try store.createSession("Block")
        try store.addTasks(["done", "open"], to: s.id)
        let done = try store.openTasks(in: s.id)[0]
        try store.setTask(done.id, done: true)
        _ = try store.deleteSession(s.id)
        #expect(try store.sessions().isEmpty)
        #expect(try store.history().map(\.task.title) == ["done"])
        // Recovering needs a session to return to, but must not resurrect what was deleted with it.
        try store.recoverTask(done.id)
        #expect(try store.sessions().map(\.title) == ["Block"])
        #expect(try titles(s) == ["done"])
    }

    @Test func clearingHistoryCanBeUndoneAndSparesOpenTasks() throws {
        let s = try store.createSession("s")
        try store.addTasks(["a", "b"], to: s.id)
        try store.setTask(try store.openTasks(in: s.id)[0].id, done: true)
        let deletion = try store.clearHistory()
        #expect(try store.history().isEmpty)
        #expect(try titles(s) == ["b"])
        // Clearing the record does not un-do today's work.
        #expect(try store.sessions()[0].doneToday == 1)
        try store.undo(deletion)
        #expect(try store.history().count == 1)
    }

    @Test func commentsKeepTheirOrderAndCanBeEditedAndDeleted() throws {
        let s = try store.createSession("s")
        try store.addTasks(["a"], to: s.id)
        let a = try store.openTasks(in: s.id)[0].id
        for body in ["one", "two", "three"] { try store.addComment(body, to: a) }
        let comments = try store.openTasks(in: s.id)[0].comments
        try store.editComment(comments[0].id, to: "ONE")
        let deletion = try store.deleteComment(comments[1].id)
        #expect(try store.openTasks(in: s.id)[0].comments.map(\.body) == ["ONE", "three"])
        try store.undo(deletion)
        #expect(try store.openTasks(in: s.id)[0].comments.map(\.body) == ["ONE", "two", "three"])
    }

    /// Tasks may name patients, so deleted text must really leave the disk.
    @Test func purgingErasesDeletedRowsButNothingElse() throws {
        let s = try store.createSession("s")
        try store.addTasks(["ZEBRA-SECRET", "kept"], to: s.id)
        let secret = try store.openTasks(in: s.id)[0]
        try store.addComment("ZEBRA-NOTE", to: secret.id)
        _ = try store.deleteTask(secret.id)
        try store.purgeDeleted(before: f.now)
        #expect(f.rawCount("SELECT count(*) FROM tasks") == 2, "purged too early")
        f.now += 1
        try store.purgeDeleted(before: f.now)
        #expect(f.rawCount("SELECT count(*) FROM tasks") == 1)
        #expect(f.rawCount("SELECT count(*) FROM comments") == 0)
        // Look while the store is still open: doto runs for days, so closing cannot be what erases it.
        for name in try FileManager.default.contentsOfDirectory(atPath: f.folder.path) {
            let bytes = try Data(contentsOf: f.folder.appending(path: name))
            #expect(bytes.range(of: Data("ZEBRA".utf8)) == nil, "still readable in \(name)")
        }
        try f.reopen()
        #expect(try titles(s) == ["kept"])
    }

    @Test func purgingADeletedSessionKeepsItsHistory() throws {
        let s = try store.createSession("Block")
        try store.addTasks(["done"], to: s.id)
        try store.setTask(try store.openTasks(in: s.id)[0].id, done: true)
        _ = try store.deleteSession(s.id)
        f.now += 1
        try store.purgeDeleted(before: f.now)
        #expect(try store.history().map(\.sessionTitle) == ["Block"])
    }

    @Test func writingToAMissingTaskFailsInsteadOfLosingIt() {
        #expect(throws: (any Error).self) { try store.addComment("x", to: UUID()) }
        #expect(throws: (any Error).self) { try store.addTasks(["x"], to: UUID()) }
    }

    @Test func aDamagedFileIsReportedAndLeftAlone() throws {
        let path = f.folder.appending(path: "broken.sqlite")
        let garbage = Data(repeating: 0x41, count: 8192)
        try garbage.write(to: path)
        #expect(throws: (any Error).self) { _ = try Store(path: path.path) }
        #expect(try Data(contentsOf: path) == garbage)
    }

    @Test func aFileFromANewerVersionIsRefused() throws {
        var db: OpaquePointer?
        let path = f.folder.appending(path: "future.sqlite").path
        sqlite3_open(path, &db)
        sqlite3_exec(db, "PRAGMA user_version = 99", nil, nil, nil)
        sqlite3_close(db)
        #expect(throws: (any Error).self) { _ = try Store(path: path) }
    }

    /// Ten years of heavy use must still open without a visible wait.
    @Test func staysFastWithALongHistory() throws {
        let s = try store.createSession("s")
        try store.addTasks((0..<20_000).map { "task \($0)" }, to: s.id)
        for task in try store.openTasks(in: s.id).prefix(200) { try store.addComment("n", to: task.id) }
        f.rawExecute("UPDATE tasks SET completed_at = 1000 + rowid WHERE rowid > 50")
        let clock = ContinuousClock()
        let opening = try clock.measure { _ = try store.sessions(); _ = try store.openTasks(in: s.id) }
        var entries = 0
        let history = try clock.measure { entries = try store.history().count }
        #expect(entries == 19_950)
        print("PERF opening \(opening), history \(history)")
        #expect(opening < .milliseconds(30))
        #expect(history < .milliseconds(600))
    }
}
