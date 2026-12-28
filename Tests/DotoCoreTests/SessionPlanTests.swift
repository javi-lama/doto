import Foundation
import Testing
@testable import DotoCore

@Suite struct SessionPlanTests {
    let f: Fixture
    init() throws { f = try Fixture() }
    private var store: Store { f.store }

    /// A session with these tasks, written the way the app writes them.
    private func make(_ titles: String..., named name: String = "s") throws -> SessionSnapshot {
        let session = try store.createSession(name)
        try store.addTasks(titles, to: session.id)
        return try store.snapshot(of: session.id)
    }

    private func titles(_ s: SessionSnapshot) throws -> [String] { try store.snapshot(of: s.id).open.map(\.title) }
    private func keep(_ s: SessionSnapshot) -> [PlannedTask] { s.open.map { .existing($0.id, rewording: nil) } }
    private func new(_ title: String) -> PlannedTask { .new(NewTask(title: title, comment: nil)) }

    /// A refusal must give its exact reason and leave the session as it was.
    private func refuses(_ plan: [PlannedTask], for s: SessionSnapshot, with error: PlanError, at location: SourceLocation = #_sourceLocation) throws {
        #expect(throws: error, sourceLocation: location) { try store.update(s.id, from: s.revision, to: plan) }
        #expect(try store.snapshot(of: s.id) == s, sourceLocation: location)
    }

    /// The same for a new session, which must not be left behind either.
    private func refuses(session name: String, with tasks: [NewTask], beside s: SessionSnapshot, error: PlanError, at location: SourceLocation = #_sourceLocation) throws {
        let before = try store.sessions()
        #expect(throws: error, sourceLocation: location) { try store.createSession(name, with: tasks) }
        #expect(try store.sessions() == before, sourceLocation: location)
        #expect(try store.snapshot(of: s.id) == s, sourceLocation: location)
    }

    // MARK: Reading

    @Test func aSnapshotHoldsTheSessionAsTheUserSeesIt() throws {
        let s = try make("a", "b", named: "Block")
        try store.addComment("note", to: s.open[1].id)
        let read = try store.snapshot(of: s.id)
        #expect(read.id == s.id && read.title == "Block" && read.checked.isEmpty)
        #expect(read.open == (try store.openTasks(in: s.id)))
        #expect(read.open[1].comments.map(\.body) == ["note"])
    }

    /// Claude may read in one process and update in another, so the code cannot depend on either.
    @Test func theRevisionDependsOnlyOnTheTasks() throws {
        let s = try make()
        for (n, title) in [(2, "two"), (1, "Té \"one\"")] {
            let id = "11111111-1111-1111-1111-111111111111".replacing("1", with: "\(n)")
            f.rawExecute("INSERT INTO tasks (id, session_id, title, position, created_at) VALUES ('\(id)', '\(s.id)', '\(title)', \(n), 0)")
        }
        // Worked out in Python, from [["1111…","Té \"one\""],["2222…","two"]].
        #expect(try store.snapshot(of: s.id).revision == "559f62080488a23b")
    }

    @Test func checkedTasksAreTheLastFifty() throws {
        let s = try make("open", named: "s")
        try store.addTasks((1...51).map { "\($0)" }, to: s.id)
        for task in try store.openTasks(in: s.id).dropFirst() { f.now += 60; try store.setTask(task.id, done: true) }
        #expect(try store.snapshot(of: s.id).checked == (2...51).reversed().map { "\($0)" })
        _ = try store.deleteTask(try #require(try store.history().first).id)
        #expect(try store.snapshot(of: s.id).checked == (1...50).reversed().map { "\($0)" })
        #expect(try titles(s) == ["open"])
    }

    @Test func aDeletedOrUnknownSessionIsNotFound() throws {
        let s = try make("a")
        _ = try store.deleteSession(s.id)
        for id in [s.id, UUID()] {
            #expect(throws: PlanError.noSuchSession) { try store.snapshot(of: id) }
            #expect(throws: PlanError.noSuchSession) { try store.update(id, from: "outdated too", to: [new("x")]) }
        }
        #expect(f.rawCount("SELECT count(*) FROM tasks") == 1)
    }

    // MARK: Updating

    @Test func anUpdateFitsNewTasksAroundTheOldOnes() throws {
        let s = try make("a", "b", "c"); let (a, b, c) = (s.open[0].id, s.open[1].id, s.open[2].id)
        let after = try store.update(s.id, from: s.revision, to: [
            .existing(c, rewording: nil), .new(NewTask(title: "x", comment: nil)),
            .existing(a, rewording: "A1"), .existing(b, rewording: "b"), .new(NewTask(title: "y", comment: "why"))])
        #expect(after.open.map(\.title) == ["c", "x", "A1", "b", "y"])
        #expect([after.open[0].id, after.open[2].id, after.open[3].id] == [c, a, b])
        #expect(after.open.map { $0.comments.map(\.body) } == [[], [], ["Was: a"], [], ["why"]])
        #expect(try store.snapshot(of: s.id) == after && after.revision != s.revision)
    }

    @Test func leavingOutATaskIsRefused() throws {
        let s = try make("a", "b", "c")
        try refuses([.existing(s.open[2].id, rewording: nil), new("x"), .existing(s.open[0].id, rewording: nil)], for: s, with: .missing(["b"]))
        try refuses([], for: s, with: .missing(["a", "b", "c"]))
    }

    @Test func namingATaskTwiceIsRefused() throws {
        let s = try make("a", "b")
        try refuses(keep(s) + [.existing(s.open[0].id, rewording: "a, part two")], for: s, with: .repeated("a"))
    }

    @Test func aTaskFromAnotherSessionIsRefused() throws {
        let other = try make("z"), s = try make("a", "b", "c")
        let foreign = other.open[0].id, checked = s.open[1].id, deleted = s.open[2].id
        try refuses(keep(s) + [.existing(foreign, rewording: "mine")], for: s, with: .unknownTask(foreign.uuidString))
        #expect(try store.snapshot(of: other.id) == other)
        try store.setTask(checked, done: true)
        _ = try store.deleteTask(deleted)
        let now = try store.snapshot(of: s.id)
        for id in [checked, deleted] {
            try refuses(keep(now) + [.existing(id, rewording: "back")], for: now, with: .unknownTask(id.uuidString))
        }
    }

    @Test func anyChangeInTheAppMakesTheRevisionOutdated() throws {
        let changes: [(String, (SessionSnapshot) throws -> Void)] = [
            ("add", { try store.addTasks(["c"], to: $0.id) }),
            ("check", { try store.setTask($0.open[0].id, done: true) }),
            ("rename", { try store.renameTask($0.open[0].id, to: "a, but clearer") }),
            ("move", { try store.moveTask($0.open[1].id, after: nil) }),
            ("delete", { _ = try store.deleteTask($0.open[0].id) }),
        ]
        for (name, change) in changes {
            let s = try make("a", "b")
            try change(s)
            let changed = try store.snapshot(of: s.id)
            #expect(throws: PlanError.outdated, "\(name)") { try store.update(s.id, from: s.revision, to: keep(s) + [new("x")]) }
            #expect(try store.snapshot(of: s.id) == changed, "\(name)")
        }
    }

    @Test func repeatingAnUpdateAddsNothing() throws {
        let s = try make("a")
        let plan = keep(s) + [new("x")]
        let after = try store.update(s.id, from: s.revision, to: plan)
        #expect(throws: PlanError.outdated) { try store.update(s.id, from: s.revision, to: plan) }
        #expect(try store.snapshot(of: s.id) == after)
        #expect(f.rawCount("SELECT count(*) FROM tasks") == 2)
    }

    @Test func aCheckedOrDeletedTaskStillReturnsToItsPlace() throws {
        let s = try make("a", "b", "c", "d"); let (b, c) = (s.open[1].id, s.open[2].id)
        try store.setTask(b, done: true); let deletion = try store.deleteTask(c)
        let now = try store.snapshot(of: s.id)
        _ = try store.update(s.id, from: now.revision, to: [
            .existing(now.open[0].id, rewording: nil), .new(NewTask(title: "x", comment: nil)), .existing(now.open[1].id, rewording: nil)])
        try store.recoverTask(b); try store.undo(deletion)
        #expect(try store.snapshot(of: s.id).open.map(\.title) == ["a", "b", "c", "x", "d"])
    }

    @Test func aFailureHalfwayLeavesNothingBehind() throws {
        let s = try make("a", "b")
        f.rawExecute("CREATE TRIGGER stop BEFORE INSERT ON comments BEGIN SELECT RAISE(ABORT, 'full'); END")
        #expect(throws: (any Error).self) { try store.update(s.id, from: s.revision, to: [
            .new(NewTask(title: "x", comment: nil)), .existing(s.open[1].id, rewording: "B"), .existing(s.open[0].id, rewording: nil)]) }
        #expect(throws: (any Error).self) { try store.createSession("New", with: [NewTask(title: "x", comment: "c")]) }
        #expect(try store.snapshot(of: s.id) == s)
        #expect(f.rawCount("SELECT count(*) FROM tasks") == 2 && f.rawCount("SELECT count(*) FROM sessions") == 1)
    }

    // MARK: Titles

    @Test func titlesHaveLimits() throws {
        let s = try make("a")
        for title in [String(repeating: "x", count: 121), "", "  ", "a\nb", "a\u{2028}b", "\0", "a\0b"] {
            let error = PlanError.badTitle(title == "  " ? "" : title)
            try refuses(keep(s) + [new(title)], for: s, with: error)
            try refuses([.existing(s.open[0].id, rewording: title)], for: s, with: error)
            try refuses(session: "New", with: [NewTask(title: title, comment: nil)], beside: s, error: error)
            try refuses(session: title, with: [NewTask(title: "x", comment: nil)], beside: s, error: error)
        }
        // The spaces around a title do not count, and are not saved.
        let (x, y) = (String(repeating: "x", count: 120), String(repeating: "é", count: 120))
        let after = try store.update(s.id, from: s.revision, to: [.existing(s.open[0].id, rewording: " \(x) "), new("\t\(y)\n")])
        #expect(after.open.map(\.title) == [x, y])
        let created = try store.createSession(" \(x) ", with: [NewTask(title: " \(y) ", comment: nil)])
        #expect(created.title == x && created.open.map(\.title) == [y])
    }

    @Test func aNulCharacterDoesNotCutACommentShort() throws {
        let created = try store.createSession("New", with: [
            NewTask(title: "a", comment: "keep\0lost"), NewTask(title: "b", comment: "\0"), NewTask(title: "c", comment: " \0 ")])
        #expect(created.open.map { $0.comments.map(\.body) } == [["keeplost"], [], []])
        let after = try store.update(created.id, from: created.revision, to: keep(created) + [.new(NewTask(title: "d", comment: "keep\0lost"))])
        #expect(after.open.last?.comments.map(\.body) == ["keeplost"])
    }

    @Test func theUsersOwnTitlesAreNotJudged() throws {
        let long = String(repeating: "x", count: 200)
        let s = try make(long, "same", "same")
        let plan = s.open.reversed().map { PlannedTask.existing($0.id, rewording: $0.title) }
        let after = try store.update(s.id, from: s.revision, to: plan)
        #expect(after.open.map(\.title) == ["same", "same", long])
        #expect(after.open.allSatisfy { $0.comments.isEmpty })
    }

    @Test func atMostTwentyNewTasks() throws {
        // The user's own tasks do not count towards the limit.
        let session = try store.createSession("s")
        try store.addTasks((1...25).map { "own \($0)" }, to: session.id)
        let s = try store.snapshot(of: session.id)
        let tasks = (1...21).map { NewTask(title: "\($0)", comment: nil) }
        try refuses(keep(s) + tasks.map(PlannedTask.new), for: s, with: .tooMany(21))
        try refuses(session: "New", with: tasks, beside: s, error: .tooMany(21))
        let after = try store.update(s.id, from: s.revision, to: keep(s) + tasks.dropLast().map(PlannedTask.new))
        #expect(after.open.count == 45)
        #expect(try store.createSession("New", with: tasks.dropLast()).open.count == 20)
    }

    @Test func aNewTaskMayNotRepeatATitle() throws {
        let s = try make("open the template", "te")
        try refuses(keep(s) + [new(" Open  THE template")], for: s, with: .duplicate("Open  THE template"))
        try refuses([new("Y")] + keep(s) + [new("y")], for: s, with: .duplicate("y"))
        try refuses(session: "New", with: [NewTask(title: "Y", comment: nil), NewTask(title: "y", comment: nil)], beside: s, error: .duplicate("y"))
        // What counts is the list as it will be: a new wording is taken, and the old one is free.
        let reworded: [PlannedTask] = [.existing(s.open[0].id, rewording: "find it"), .existing(s.open[1].id, rewording: nil)]
        try refuses([new("Find it")] + reworded, for: s, with: .duplicate("Find it"))
        let after = try store.update(s.id, from: s.revision, to: reworded + [new("open the template"), new("té")])
        #expect(after.open.map(\.title) == ["find it", "te", "open the template", "té"])
    }

    // MARK: New sessions

    @Test func aNewSessionStartsWithItsTasks() throws {
        let s = try store.createSession("Abstract", with: [
            NewTask(title: "b", comment: " why\nand how "), NewTask(title: "a", comment: ""), NewTask(title: "c", comment: " \n ")])
        #expect(s.title == "Abstract" && s.checked.isEmpty)
        #expect(s.open.map(\.title) == ["b", "a", "c"])
        #expect(s.open.map { $0.comments.map(\.body) } == [["why\nand how"], [], []])
        #expect(try store.snapshot(of: s.id) == s)
        #expect(try store.sessions().map(\.id) == [s.id])
    }

    @Test func aSessionNameIsUsedOnce() throws {
        let s = try make("a", named: "My tasks")
        let tasks = [NewTask(title: "x", comment: nil)]
        try refuses(session: " my  TASKS ", with: tasks, beside: s, error: .sessionExists(s.id))
        _ = try store.deleteSession(s.id)
        #expect(try store.createSession("My tasks", with: tasks).open.map(\.title) == ["x"])
    }

    @Test func aNewSessionNeedsATask() throws {
        try refuses(session: "New", with: [], beside: try make("a"), error: .noTasks)
    }

    // MARK: Everything at once

    @Test func randomUpdatesNeverLoseATask() throws {
        var random = SplitMix(state: 27)
        let s = try make("t1", "t2", "t3", "t4", "t5")
        var known = Set(s.open.map(\.id)), checked: [UUID] = []
        var (rewordings, additions, recoveries) = (0, 0, 0)
        let elapsed = try ContinuousClock().measure {
            for round in 0..<300 {
                f.now += 1
                if Int.random(in: 0..<3, using: &random) == 0, let task = try store.openTasks(in: s.id).randomElement(using: &random) {
                    try store.setTask(task.id, done: true)
                    checked.append(task.id)
                }
                if Int.random(in: 0..<4, using: &random) == 0, let index = checked.indices.randomElement(using: &random) {
                    try store.recoverTask(checked.remove(at: index))
                    recoveries += 1
                }

                let before = try store.snapshot(of: s.id)
                // Each line of the plan, beside what must come of it.
                var lines: [(planned: PlannedTask, id: UUID?, title: String, comments: [String])] = []
                for (index, task) in before.open.shuffled(using: &random).enumerated() {
                    let comments = task.comments.map(\.body)
                    switch Int.random(in: 0..<10, using: &random) {
                    case 0:
                        let title = "reworded \(round)-\(index)"
                        lines.append((.existing(task.id, rewording: title), task.id, title, comments + ["Was: \(task.title)"]))
                        rewordings += 1
                    case 1: lines.append((.existing(task.id, rewording: task.title), task.id, task.title, comments))
                    default: lines.append((.existing(task.id, rewording: nil), task.id, task.title, comments))
                    }
                }
                for n in 0..<[0, 0, 1, 2].randomElement(using: &random)! {
                    let title = "new \(round)-\(n)"
                    lines.insert((new(title), nil, title, []), at: Int.random(in: 0...lines.count, using: &random))
                    additions += 1
                }

                let after = try store.update(s.id, from: before.revision, to: lines.map(\.planned))
                try #require(after.open.map(\.title) == lines.map(\.title), "round \(round)")
                try #require(zip(after.open, lines).allSatisfy { $1.id == nil || $0.id == $1.id }, "round \(round)")
                try #require(after.open.map { $0.comments.map(\.body) } == lines.map(\.comments), "round \(round)")
                known.formUnion(after.open.map(\.id))
                let present = try after.open.map(\.id) + store.history().map(\.id)
                try #require(present.count == known.count && Set(present) == known, "round \(round)")
            }
        }
        #expect(known.count == 5 + additions)
        // Without this the rounds could pass by never doing anything.
        #expect(rewordings > 100 && additions > 100 && recoveries > 30, "rewordings \(rewordings), additions \(additions), recoveries \(recoveries)")
        print("PERF 300 random updates \(elapsed)")
        #expect(elapsed < .seconds(5))
    }
}
