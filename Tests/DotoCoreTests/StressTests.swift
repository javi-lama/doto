import Foundation
import Testing
@testable import DotoCore

/// Bugs nobody thought of: random things the user does, with Claude saving in between.
@MainActor @Suite struct StressTests {
    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// The same seeds each time, so a failure can be repeated.
    @Test(arguments: 1...20) func nothingIsLostWhileBothWrite(seed: UInt64) throws {
        let f = try Fixture()
        let later = ManualScheduler()
        let model = AppModel(store: f.store, now: { f.now }, calendar: Fixture.calendar, after: later.schedule)
        let claude = try Store(path: f.path, existing: true, now: { f.now }, calendar: Fixture.calendar)
        var dice = Dice(state: seed), made = 0, log: [String] = []
        /// Every task ever made and not deleted, by id, with the wording it must have.
        var expected: [UUID: String] = [:], deleted: [[UUID: String]] = []
        func name() -> String { made += 1; return "t\(made)" }
        /// Takes in tasks just added, whose ids only the store knows.
        func adopt() throws {
            for s in try claude.sessions() { for t in try claude.openTasks(in: s.id) where expected[t.id] == nil { expected[t.id] = t.title } }
        }
        func commit() {
            if case .task(let id) = model.editing, !model.editingText.isEmpty, model.editingText.hasPrefix("typed") { expected[id] = model.editingText }
        }

        for step in 0..<250 {
            f.now += 1
            let open = model.tasks.filter { !$0.isDone }
            let action = Int.random(in: 0..<15, using: &dice)
            log.append("\(action)")
            switch action {
            case 0, 1:
                model.taskDraft = (0..<Int.random(in: 1...3, using: &dice)).map { _ in name() }.joined(separator: "\n")
                model.submitTask()
                #expect(model.taskDraft.isEmpty)
            case 2:
                guard let t = model.tasks.randomElement(using: &dice) else { continue }
                commit()
                model.toggle(t)
            case 3: later.runAll()
            case 4:
                guard let t = open.randomElement(using: &dice) else { continue }
                model.beginReordering()
                if Bool.random(using: &dice) { later.runAll() }
                model.endReordering(t.id, at: Int.random(in: 0...model.tasks.count, using: &dice))
            case 5, 6:
                guard let t = open.randomElement(using: &dice), model.editing != .task(t.id) else { continue }
                commit()
                model.expand(t.id)
                model.beginEditing(.task(t.id), text: t.title)
                if Bool.random(using: &dice) { model.editingText = "typed \(name())" }
            case 7:
                guard let t = open.randomElement(using: &dice) else { continue }
                if model.expandedTask != t.id { commit() }
                model.deleteTask(t.id)
                deleted.append([t.id: expected.removeValue(forKey: t.id) ?? ""])
            case 8:
                guard let last = deleted.popLast() else { continue }
                model.undo()
                expected.merge(last) { $1 }
            case 9: commit(); model.panelDidClose(); model.panelWillOpen()
            case 10: commit(); model.commitEditing()
            case 11:
                commit()
                model.showSessions()
                if model.sessions.count < 4, Bool.random(using: &dice) { model.sessionDraft = "s\(name())"; model.submitSession() }
                else if let s = model.sessions.randomElement(using: &dice) { model.open(s) }
            case 12:
                commit()
                model.showHistory()
                if let entry = model.history.first?.entries.first { model.recover(entry.id) }
                model.back()
                if model.screen != .tasks, let s = model.sessions.first { model.open(s) }
            default:
                // Claude shuffles a session, rewords one task and adds one.
                guard let s = try claude.sessions().randomElement(using: &dice) else { continue }
                let now = try claude.snapshot(of: s.id)
                var plan: [PlannedTask] = now.open.shuffled(using: &dice).map { .existing($0.id, rewording: nil) }
                if case .existing(let id, _)? = plan.first { let title = name(); plan[0] = .existing(id, rewording: title); expected[id] = title }
                plan.insert(.new(NewTask(title: name())), at: Int.random(in: 0...plan.count, using: &dice))
                _ = try claude.update(s.id, from: now.revision, to: plan)
                if Bool.random(using: &dice) { model.ringWillShow() }
            }
            try adopt()

            var stored: [UUID: String] = [:]
            for s in try claude.sessions() {
                let tasks = try claude.openTasks(in: s.id)
                for t in tasks { stored[t.id] = t.title }
            }
            for entry in try claude.history() { stored[entry.id] = entry.task.title }
            let trail = "seed \(seed), step \(step), actions \(log.suffix(6).joined(separator: " "))"
            #expect(stored == expected, "\(trail)")
            #expect(model.toast?.isError != true, "\(trail): \(model.toast?.message ?? "")")
            #expect(model.expandedTask == nil || model.tasks.contains { $0.id == model.expandedTask }, "\(trail)")
            guard stored == expected, model.toast?.isError != true else { return }
        }
        #expect(f.rawCount("SELECT count(*) FROM (SELECT 1 FROM tasks GROUP BY session_id, position HAVING count(*) > 1)") == 0)
    }
}
