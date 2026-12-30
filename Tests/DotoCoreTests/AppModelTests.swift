import Foundation
import Testing
@testable import DotoCore

/// Collects delayed work so tests decide when time passes.
@MainActor final class ManualScheduler {
    private var jobs: [(delay: TimeInterval, work: @MainActor () -> Void)] = []
    func schedule(_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) { jobs.append((delay, work)) }
    func runAll() { let due = jobs; jobs = []; due.forEach { $0.work() } }
    func runFirst() { jobs.removeFirst().work() }
}

@MainActor @Suite struct AppModelTests {
    let f: Fixture
    let later = ManualScheduler()
    let model: AppModel

    init() throws {
        f = try Fixture()
        model = AppModel(store: f.store, now: { [f] in f.now }, calendar: Fixture.calendar, after: later.schedule)
    }

    private func add(_ titles: String...) { for t in titles { model.taskDraft = t; model.submitTask() } }
    private var titles: [String] { model.tasks.map(\.title) }

    /// What a second launch would see.
    private func relaunched() throws -> AppModel {
        try f.reopen()
        return AppModel(store: f.store, now: { [f] in f.now }, calendar: Fixture.calendar, after: later.schedule)
    }

    @Test func firstLaunchIsReadyForTyping() {
        #expect(model.screen == .tasks)
        #expect(model.current?.title == "My tasks")
        #expect(model.tasks.isEmpty)
    }

    @Test func theRingCountsTasksAddedByClaude() throws {
        let claude = try Store(path: f.path, existing: true)
        try claude.addTasks(["a", "b"], to: try #require(model.current).id)
        model.ringWillShow()
        #expect(model.current?.openCount == 2)
    }

    @Test func onlyTheUsersOwnActionsPutATaskAtTheEnd() throws {
        add("a", "b")
        let mine = model.appendedByUser
        #expect(mine == 2)
        let claude = try Store(path: f.path, existing: true)
        try claude.addTasks(["from Claude"], to: try #require(model.current).id)
        model.panelWillOpen()
        #expect(titles == ["a", "b", "from Claude"])
        #expect(model.appendedByUser == mine)
        try claude.addTasks(["more from Claude"], to: try #require(model.current).id)
        model.toggle(model.tasks[0])
        #expect(titles.last == "more from Claude")
        #expect(model.appendedByUser == mine)
        add("c")
        #expect(model.appendedByUser == mine + 1)
    }

    private func claudeAdds(_ titles: String...) throws {
        try Store(path: f.path, existing: true).addTasks(titles, to: try #require(model.current).id)
    }

    private var arrivals: [String] { model.tasks.filter { model.arrivals.contains($0.id) }.map(\.title) }

    @Test func theListStartsOverWhenClaudeAddedTasksWhileThePanelWasClosed() throws {
        model.panelWillOpen()
        add("a", "b")
        model.panelDidClose()
        #expect(model.arrivals.isEmpty)
        try claudeAdds("from Claude")
        model.ringWillShow()
        #expect(arrivals == ["from Claude"])
        // Once is enough: the panel that opens now, and later rings and panels, find nothing new.
        let first = model.arrivals
        model.panelWillOpen()
        model.panelDidClose()
        model.ringWillShow()
        model.panelWillOpen()
        #expect(model.arrivals == first)
        // Opened from Spotlight, there is no ring first.
        model.panelDidClose()
        try claudeAdds("another")
        model.panelWillOpen()
        #expect(arrivals == ["another"])
    }

    @Test func whatTheRingShowedIsStillNewWhenThePanelOpens() throws {
        try claudeAdds("a")
        model.ringWillShow()
        try claudeAdds("b")
        model.ringWillShow()
        model.panelWillOpen()
        #expect(arrivals == ["a", "b"])
    }

    @Test func tasksFirstLoadedAsThePanelClosesStillCountAsNew() throws {
        model.panelWillOpen()
        add("a")
        try claudeAdds("saved while the panel was open")
        model.panelDidClose()
        #expect(titles.count == 2)
        // Not yet: the panel is still on its way out, and its list must not jump.
        #expect(model.arrivals.isEmpty)
        model.ringWillShow()
        #expect(arrivals == ["saved while the panel was open"])
    }

    @Test func theListDoesNotStartOverForAnythingElse() throws {
        model.ringWillShow()
        model.panelWillOpen()
        add("a", "b", "c")
        model.deleteTask(model.tasks[2].id)
        model.undo()
        // On screen already when it arrives, so the list stays where the user is.
        try claudeAdds("while open")
        model.toggle(model.tasks[0])
        #expect(titles.contains("while open"))
        // Summoned on another display while open.
        model.panelWillOpen()
        #expect(model.arrivals.isEmpty)
        model.panelDidClose()
        // Claude rewords and reorders, and adds nothing.
        let claude = try Store(path: f.path, existing: true)
        let session = try #require(model.current).id
        let read = try claude.snapshot(of: session)
        _ = try claude.update(session, from: read.revision, to: read.open.reversed().map { .existing($0.id, rewording: $0.title + "!") })
        model.ringWillShow()
        #expect(titles.allSatisfy { $0.hasSuffix("!") })
        model.panelWillOpen()
        #expect(model.arrivals.isEmpty)
    }

    @Test func anotherSessionHasNoArrivals() throws {
        let first = try #require(model.current)
        try claudeAdds("from Claude")
        model.panelWillOpen()
        // Opening the session that is already open changes nothing.
        model.showSessions()
        model.open(first)
        #expect(arrivals == ["from Claude"])
        model.sessionDraft = "Other"
        model.submitSession()
        #expect(model.arrivals.isEmpty)
        // They are not new, or lit up, a second time on the way back.
        model.open(first)
        #expect(titles == ["from Claude"])
        #expect(model.arrivals.isEmpty)
    }

    @Test func undoingPutsATaskAtTheEndOnlyIfItWasLast() throws {
        add("a", "b", "c")
        let added = model.appendedByUser
        model.deleteTask(model.tasks[1].id)
        model.undo()
        #expect(titles == ["a", "b", "c"])
        #expect(model.appendedByUser == added)
        model.deleteTask(model.tasks[2].id)
        model.undo()
        #expect(titles == ["a", "b", "c"])
        #expect(model.appendedByUser == added + 1)
        // Claude's task, not the one brought back, is what is new at the end.
        model.deleteTask(model.tasks[0].id)
        try Store(path: f.path, existing: true).addTasks(["from Claude"], to: try #require(model.current).id)
        model.undo()
        #expect(titles == ["a", "b", "c", "from Claude"])
        #expect(model.appendedByUser == added + 1)
    }

    @Test func aDeletedStarterSessionDoesNotComeBack() throws {
        model.deleteSession(try #require(model.current).id)
        let again = try relaunched()
        #expect(again.sessions.isEmpty)
        #expect(again.screen == .sessions)
    }

    @Test func submittingAddsAndClearsTheField() {
        add("Ver TRSS")
        #expect(titles == ["Ver TRSS"])
        #expect(model.taskDraft == "")
        model.taskDraft = "   "
        model.submitTask()
        #expect(titles == ["Ver TRSS"])
    }

    @Test func pastingAListAddsEachLine() {
        model.taskDraft = "1. PHQ-9\n2. SRQ-13\n"
        model.submitTask()
        #expect(titles == ["PHQ-9", "SRQ-13"])
    }

    @Test func eachSessionKeepsItsOwnUnsentText() {
        let first = model.current!
        model.taskDraft = "half a thou"
        model.showSessions()
        model.sessionDraft = "Second"
        model.submitSession()
        #expect(model.current?.title == "Second")
        #expect(model.screen == .tasks)
        #expect(model.taskDraft == "")
        model.open(first)
        #expect(model.taskDraft == "half a thou")
    }

    @Test func aFailedSaveKeepsTheTextAndSaysSo() throws {
        f.rawExecute("CREATE TRIGGER full BEFORE INSERT ON tasks BEGIN SELECT RAISE(ABORT, 'disk is full'); END")
        model.taskDraft = "do not lose me"
        model.submitTask()
        #expect(model.taskDraft == "do not lose me")
        #expect(model.toast?.isError == true)
        #expect(model.toast?.message.contains("disk is full") == true)
        f.rawExecute("DROP TRIGGER full")
        model.submitTask()
        #expect(titles == ["do not lose me"])
    }

    @Test func aCheckedTaskStaysAMomentThenLeaves() {
        add("a", "b", "c")
        model.toggle(model.tasks[1])
        #expect(titles == ["a", "b", "c"])
        #expect(model.tasks[1].isDone)
        #expect(model.current?.doneToday == 1 && model.current?.openCount == 2)
        later.runAll()
        #expect(titles == ["a", "c"])
    }

    @Test func clickingAgainRightAwayUnchecksIt() {
        add("a")
        model.toggle(model.tasks[0])
        model.toggle(model.tasks[0])
        later.runAll()
        #expect(titles == ["a"])
        #expect(!model.tasks[0].isDone)
        #expect(model.current?.doneToday == 0)
    }

    /// Check, uncheck, check: the first timer must not cut the third click's moment short.
    @Test func anOldTimerDoesNotHideAReCheckedTask() {
        add("a")
        model.toggle(model.tasks[0])
        model.toggle(model.tasks[0])
        model.toggle(model.tasks[0])
        later.runFirst()
        #expect(titles == ["a"])
        later.runAll()
        #expect(titles.isEmpty)
    }

    @Test func closingThePanelSavesTheEditInProgress() throws {
        add("old")
        model.beginEditing(.task(model.tasks[0].id), text: "old")
        model.editingText = "new"
        model.panelDidClose()
        #expect(model.editing == nil)
        #expect(try relaunched().tasks.map(\.title) == ["new"])
    }

    @Test func anUntouchedEditDoesNotUndoClaudesRewording() throws {
        add("objective")
        let task = model.tasks[0]
        model.beginEditing(.task(task.id), text: task.title)
        let claude = try Store(path: f.path, existing: true)
        let seen = try claude.snapshot(of: task.sessionID)
        _ = try claude.update(seen.id, from: seen.revision, to: [.existing(task.id, rewording: "Write the objective")])
        model.panelDidClose()
        #expect(model.editing == nil)
        #expect(titles == ["Write the objective"])
        #expect(try relaunched().tasks.map(\.title) == ["Write the objective"])
    }

    @Test func anUntouchedEditOfACommentOrASessionNameWritesNothing() throws {
        add("a")
        let claude = try Store(path: f.path, existing: true)
        let task = model.tasks[0].id
        model.commentDrafts[task] = "old note"
        model.submitComment(to: task)
        let comment = model.tasks[0].comments[0]
        model.beginEditing(.comment(comment.id), text: comment.body)
        try claude.editComment(comment.id, to: "new note")
        model.commitEditing()
        #expect(model.tasks[0].comments.map(\.body) == ["new note"])

        let session = try #require(model.current)
        model.beginEditing(.session(session.id), text: session.title)
        try claude.renameSession(session.id, to: "Abstract")
        model.commitEditing()
        #expect(model.current?.title == "Abstract")
    }

    @Test func aTypedEditWinsOverClaudesRewording() throws {
        add("objective")
        let task = model.tasks[0]
        model.beginEditing(.task(task.id), text: task.title)
        let claude = try Store(path: f.path, existing: true)
        let seen = try claude.snapshot(of: task.sessionID)
        _ = try claude.update(seen.id, from: seen.revision, to: [.existing(task.id, rewording: "Write the objective")])
        model.editingText = "My objective"
        model.panelDidClose()
        #expect(titles == ["My objective"])
    }

    @Test func startingAnotherEditSavesTheFirst() {
        add("a", "b")
        model.beginEditing(.task(model.tasks[0].id), text: "a")
        model.editingText = "A"
        model.beginEditing(.task(model.tasks[1].id), text: "b")
        #expect(titles == ["A", "b"])
        #expect(model.editingText == "b")
    }

    @Test func escapeRestoresTheOldTitleAndEmptyIsNotATitle() {
        add("keep")
        model.beginEditing(.task(model.tasks[0].id), text: "keep")
        model.editingText = "oops"
        model.cancelEditing()
        #expect(titles == ["keep"])
        model.beginEditing(.task(model.tasks[0].id), text: "keep")
        model.editingText = "  \n "
        model.commitEditing()
        #expect(titles == ["keep"])
    }

    @Test func commentsAreAddedEditedAndRemoved() {
        add("a")
        let id = model.tasks[0].id
        model.commentDrafts[id] = "  Ref. 35 bloqueada "
        model.submitComment(to: id)
        #expect(model.tasks[0].comments.map(\.body) == ["Ref. 35 bloqueada"])
        #expect(model.commentDrafts[id] == nil)
        let comment = model.tasks[0].comments[0]
        model.beginEditing(.comment(comment.id), text: comment.body)
        model.editingText = "Ref. 36"
        model.commitEditing()
        #expect(model.tasks[0].comments.map(\.body) == ["Ref. 36"])
        model.deleteComment(comment.id)
        #expect(model.tasks[0].comments.isEmpty)
        model.undo()
        #expect(model.tasks[0].comments.map(\.body) == ["Ref. 36"])
    }

    @Test func undoWalksBackThroughSeveralDeletions() {
        add("a", "b")
        model.deleteTask(model.tasks[0].id)
        model.deleteTask(model.tasks[0].id)
        #expect(titles.isEmpty)
        #expect(model.toast?.canUndo == true)
        model.undo()
        #expect(titles == ["b"])
        model.undo()
        #expect(titles == ["a", "b"])
        #expect(model.toast == nil)
        model.undo()
        #expect(titles == ["a", "b"])
    }

    @Test func aToastExpiresButANewerOneIsNotCutShort() {
        add("a", "b")
        model.deleteTask(model.tasks[0].id)
        model.deleteTask(model.tasks[0].id)
        let newest = model.toast
        later.runFirst()
        #expect(model.toast == newest)
        later.runAll()
        #expect(model.toast == nil)
    }

    @Test func historyGroupsByDayAndRecovers() {
        f.now = Fixture.calendar.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 23, minute: 50))!
        add("late", "early")
        model.toggle(model.tasks[0])
        f.now += 1200
        model.toggle(model.tasks[1])
        later.runAll()
        model.showHistory()
        #expect(model.history.map { $0.entries.map(\.task.title) } == [["early"], ["late"]])
        model.recover(model.history[1].entries[0].id)
        #expect(model.history.count == 1)
        model.back()
        #expect(model.screen == .tasks)
        #expect(titles == ["late"])
    }

    @Test func backFromHistoryReturnsWhereItWasOpened() {
        model.showSessions()
        model.showHistory()
        model.back()
        #expect(model.screen == .sessions)
    }

    @Test func reorderingPersists() throws {
        add("a", "b", "c")
        model.beginReordering()
        model.endReordering(model.tasks[2].id, at: 0)
        #expect(titles == ["c", "a", "b"])
        #expect(try relaunched().tasks.map(\.title) == ["c", "a", "b"])
    }

    /// The drop position is counted on screen, where a just-checked row still takes up a place.
    @Test func reorderingPastAJustCheckedRowLandsWhereItWasDropped() {
        add("a", "b", "c", "d")
        model.toggle(model.tasks[0])
        model.beginReordering()
        model.endReordering(model.tasks[3].id, at: 1)
        #expect(titles == ["d", "b", "c"])
    }

    @Test func noRowVanishesDuringADrag() {
        add("a", "b", "c")
        model.toggle(model.tasks[0])
        model.beginReordering()
        later.runAll()
        #expect(titles == ["a", "b", "c"])
        model.endReordering(model.tasks[1].id, at: 1)
        #expect(titles == ["b", "c"])
    }

    @Test func relaunchReturnsToTheLastSession() throws {
        model.showSessions()
        model.sessionDraft = "TB questionnaires"
        model.submitSession()
        #expect(try relaunched().current?.title == "TB questionnaires")
    }

    @Test func deletingTheOpenSessionAndUndoing() {
        add("a")
        let id = model.current!.id
        model.showSessions()
        model.deleteSession(id)
        #expect(model.sessions.isEmpty && model.current == nil)
        model.undo()
        #expect(model.sessions.map(\.openCount) == [1])
        model.open(model.sessions[0])
        #expect(titles == ["a"])
    }

    // MARK: What the user typed is never lost

    @Test func deletingAnotherTaskKeepsTheEditInProgress() {
        add("a", "b")
        let a = model.tasks[0].id
        model.expand(a)
        model.beginEditing(.task(a), text: "a")
        model.editingText = "a, in more detail"
        model.deleteTask(model.tasks[1].id)
        #expect(titles == ["a, in more detail"])
    }

    @Test func deletingTheTaskBeingEditedDropsItsEdit() {
        add("a")
        let a = model.tasks[0].id
        model.beginEditing(.task(a), text: "a")
        model.editingText = "changed"
        model.deleteTask(a)
        #expect(model.editing == nil)
        model.undo()
        #expect(titles == ["a"])
    }

    @Test func anEditThatCouldNotBeSavedIsStillThere() throws {
        add("a", "b")
        let a = model.tasks[0].id
        model.beginEditing(.task(a), text: "a")
        model.editingText = "long and careful"
        try f.store.db.script("CREATE TRIGGER full BEFORE UPDATE ON tasks BEGIN SELECT RAISE(ABORT, 'disk full'); END")
        model.commitEditing()
        #expect(model.toast?.isError == true)
        // Neither closing the panel nor clicking another row may throw it away.
        model.panelDidClose()
        model.beginEditing(.task(model.tasks[1].id), text: "b")
        #expect(model.editing == .task(a) && model.editingText == "long and careful")
        try f.store.db.script("DROP TRIGGER full")
        model.commitEditing()
        #expect(titles == ["long and careful", "b"])
        #expect(model.editing == nil)
    }

    private func breakSaving() throws {
        for table in ["tasks", "comments", "sessions"] {
            try f.store.db.script("CREATE TRIGGER full_\(table) BEFORE UPDATE ON \(table) BEGIN SELECT RAISE(ABORT, 'disk full'); END")
        }
    }
    private func repairSaving() throws { for t in ["tasks", "comments", "sessions"] { try f.store.db.script("DROP TRIGGER full_\(t)") } }

    @Test func reopeningARowAfterAFailedSaveShowsWhatWasTyped() throws {
        add("a", "b")
        let (a, b) = (model.tasks[0].id, model.tasks[1].id)
        model.editTask(a)
        model.editingText = "long and careful"
        try breakSaving()
        model.commitEditing()
        model.editTask(b)
        #expect(model.editing == .task(a) && model.editingText == "long and careful")
        try repairSaving()
        model.editTask(a)
        #expect(model.editing == .task(a) && model.editingText == "long and careful")
        model.editTask(b)
        model.editTask(a)
        #expect(model.editingText == "long and careful")
        model.editingText += "!"
        model.commitEditing()
        #expect(titles == ["long and careful!", "b"])
        #expect(model.toast == nil, "the old error must not stay once everything is saved")
    }

    /// The save fails, the tick would work: the row would leave with the text still in it.
    @Test func aRowWithUnsavedTextIsNotTicked() throws {
        add("a", "b")
        let a = model.tasks[0]
        model.editTask(a.id)
        model.editingText = "typed"
        try f.store.db.script("CREATE TRIGGER full BEFORE UPDATE OF title ON tasks BEGIN SELECT RAISE(ABORT, 'disk full'); END")
        model.toggle(a)
        #expect(!model.tasks[0].isDone && model.editingText == "typed" && model.toast?.isError == true)
        model.toggle(model.tasks[1])
        #expect(model.tasks[1].isDone, "another row can still be ticked")
        try f.store.db.script("DROP TRIGGER full")
        model.toggle(a)
        later.runAll()
        #expect(titles == [])
        #expect(try f.store.history().map(\.task.title).sorted() == ["b", "typed"])
    }

    @Test func aFailedDeletionKeepsWhatWasTyped() throws {
        add("a")
        let a = model.tasks[0].id
        model.commentDrafts[a] = "note"
        model.submitComment(to: a)
        let comment = model.tasks[0].comments[0].id
        let session = try #require(model.current).id
        let edits: [(AppModel.Editing, () -> Void)] = [(.task(a), { model.deleteTask(a) }), (.comment(comment), { model.deleteComment(comment) }), (.session(session), { model.deleteSession(session) })]
        for (target, delete) in edits {
            model.beginEditing(target, text: "old")
            model.editingText = "typed"
            try breakSaving()
            delete()
            #expect(model.editing == target && model.editingText == "typed")
            try repairSaving()
            model.cancelEditing()
        }
    }

    /// The save of a failed, so the edit is still on a while b is the open row.
    @Test func deletingTheOpenRowKeepsAnEditOfAnother() throws {
        add("a", "b")
        let (a, b) = (model.tasks[0].id, model.tasks[1].id)
        model.editTask(a)
        model.editingText = "typed"
        try breakSaving()
        model.expand(b)
        try repairSaving()
        model.deleteTask(b)
        #expect(titles == ["typed"])
    }

    @Test func deletingATaskDropsTheEditOfItsComment() throws {
        add("a", "b")
        let a = model.tasks[0].id
        model.commentDrafts[a] = "note"
        model.submitComment(to: a)
        model.beginEditing(.comment(model.tasks[0].comments[0].id), text: "note")
        model.editingText = "changed"
        model.deleteTask(a)
        #expect(model.editing == nil)
        model.undo()
        #expect(model.tasks[0].comments.map(\.body) == ["note"])
    }

    @Test func nothingButInvisibleCharactersIsNothing() {
        add("a", "\0", " \0\n\0 ")
        let a = model.tasks[0].id
        model.commentDrafts[a] = "\0"
        model.submitComment(to: a)
        model.editTask(a)
        model.editingText = "\0"
        model.commitEditing()
        #expect(titles == ["a"] && model.tasks[0].comments.isEmpty)
    }

    @Test func aDropSkipsRowsJustChecked() {
        add("a", "b", "c", "d")
        model.toggle(model.tasks[1])
        model.beginReordering()
        model.endReordering(model.tasks[3].id, at: 2)
        #expect(titles == ["a", "d", "c"])
    }

    @Test func aFailedUndoCanBeTriedAgain() throws {
        add("a")
        model.deleteTask(model.tasks[0].id)
        try f.store.db.script("CREATE TRIGGER full BEFORE UPDATE ON tasks BEGIN SELECT RAISE(ABORT, 'disk full'); END")
        model.undo()
        #expect(titles == [] && model.toast?.isError == true && model.toast?.canUndo == true)
        try f.store.db.script("DROP TRIGGER full")
        model.undo()
        #expect(titles == ["a"])
    }

    @Test func clearingATitleShowsWhatClaudeSavedMeanwhile() throws {
        add("a")
        let a = model.tasks[0].id
        model.beginEditing(.task(a), text: "a")
        try Store(path: f.path, existing: true).renameTask(a, to: "from Claude")
        model.editingText = "  "
        model.commitEditing()
        #expect(titles == ["from Claude"])
    }

    /// An open row that is gone would swallow the next Esc, and its draft would take the cursor nowhere.
    @Test func aRowThatIsGoneIsNoLongerOpen() {
        add("a")
        let task = model.tasks[0]
        model.toggle(task)
        model.expand(task.id)
        later.runAll()
        #expect(titles == [])
        #expect(model.expandedTask == nil)
    }

    @Test func textAfterANulIsKept() {
        model.taskDraft = "dose\0 5 mg"
        model.submitTask()
        #expect(titles == ["dose 5 mg"])
    }

    /// The panel shows a, b, c. Claude puts x and y first, then the user drops c between a and b.
    @Test func aDropLandsBetweenTheRowsOnScreen() throws {
        add("a", "b", "c")
        let id = try #require(model.current).id
        let claude = try Store(path: f.path, existing: true)
        let now = try claude.snapshot(of: id)
        _ = try claude.update(id, from: now.revision, to: [.new(NewTask(title: "x")), .new(NewTask(title: "y"))] + now.open.map { .existing($0.id, rewording: nil) })
        model.beginReordering()
        model.endReordering(model.tasks[2].id, at: 1)
        #expect(titles == ["x", "y", "a", "c", "b"])
    }

    /// doto stays open for days, so opening the panel has to notice a new day.
    @Test func progressRestartsOnANewDayWithoutARelaunch() {
        add("a", "b")
        model.toggle(model.tasks[0])
        #expect(model.current?.progress == 0.5)
        model.panelDidClose()
        f.now += 86_400
        model.panelWillOpen()
        #expect(model.current?.progress == 0)
        #expect(titles == ["b"])
    }

    @Test func deletedTextLeavesTheDiskAfterADay() {
        add("secret")
        model.deleteTask(model.tasks[0].id)
        f.now += 3600
        model.panelWillOpen()
        #expect(f.rawCount("SELECT count(*) FROM tasks") == 1)
        f.now += 86_400
        model.panelWillOpen()
        #expect(f.rawCount("SELECT count(*) FROM tasks") == 0)
    }
}

/// WCAG contrast on the real palette. The panel is translucent, so each colour is checked over the
/// surface with pure white and pure black behind it: the worst wallpaper there is.
@Suite struct PaletteTests {
    private func luminance(_ c: RGB) -> Double {
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.red) + 0.7152 * linear(c.green) + 0.0722 * linear(c.blue)
    }
    private func contrast(_ a: RGB, _ b: RGB) -> Double {
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    @Test(arguments: [Palette.light, Palette.dark], [RGB(0xFFFFFF), RGB(0x000000)])
    func textIsReadableOverAnyWallpaper(palette: Palette, wallpaper: RGB) {
        let surface = palette.surface.over(wallpaper, opacity: Palette.surfaceOpacity)
        let focused = palette.accent.over(surface, opacity: Palette.washOpacity)
        // The two glows sit in opposite corners, so the worst spot is the middle of either one.
        let glowing = [palette.sky, palette.pink].map { $0.over(surface, opacity: Palette.glowOpacity) }
        let glowingRows = glowing.map { palette.accent.over($0, opacity: Palette.washOpacity) }
        for background in [surface, focused] + glowing + glowingRows {
            #expect(contrast(palette.ink, background) >= 7)
            #expect(contrast(palette.quiet, background) >= 4.5)
            #expect(contrast(palette.accent, background) >= 4.5)
            #expect(contrast(palette.danger, background) >= 4.5)
        }
        // The tick lies on a blend of these two.
        #expect(contrast(palette.onAccent, palette.accent) >= 4.5)
        #expect(contrast(palette.onAccent, palette.pink) >= 4.5)
    }
}
