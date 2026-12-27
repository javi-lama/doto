# Claude Connector Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Claude can read a doto session, then add, reorder and reword its tasks when Javier asks, without ever losing one.

**Architecture:** All rules live in `DotoCore`: the store gains "read a session" and "apply a new order" as single transactions, and `Connector` turns one JSON-RPC line into one reply. `doto-mcp` is a thin program inside `doto.app` that pipes stdin to `Connector` and its replies to stdout. The app itself changes only where it finds its data folder and when it refreshes the ring.

**Tech Stack:** Swift 6.2, SQLite, CryptoKit (part of macOS), MCP over stdio. zsh and `/usr/bin/python3` for scripts.

**Spec:** `docs/superpowers/specs/2026-12-27-claude-connector-design.md`

## Global Constraints

- No dependencies. `DotoCore` must not import AppKit or SwiftUI.
- No schema change. Never edit `Store.migrations`.
- Use `./scripts/test.sh`, not bare `swift build` or `swift test`.
- Never run a test build against the real data folder. Set `DOTO_DATA_DIR`.
- At most 20 new tasks per call. A title that is new or reworded is one non-empty line of at most 120 characters.
- A reworded task keeps its old text as a comment: `Was: <old title>`.
- The connector never creates or migrates the database, and never checks off or deletes tasks or changes existing comments.
- Rules file: `instructions.md` in the data folder. Never overwritten.
- `doto-mcp` writes only MCP messages to stdout, one per line.
- Work in a worktree on branch `feat/claude-connector`, from `main`. Copy this plan and the spec into it and commit them first.

## Review Focus

1. **The ring after an export.** It shows the count from the last time the panel closed. A person expects the new number as soon as they hover. (Task 5)
2. **Javier's own long or repeated titles.** The limits apply to what Claude writes. A 200-character task he typed, or two with the same name, must pass through an update untouched. (Task 2)
3. **doto updated while Claude is still running.** The old connector keeps running beside a newer database. It must refuse and say what to do, not write. (Task 3)
4. **A rules file that was emptied, or saved in another encoding.** Empty means the defaults apply; unreadable is reported. The file is left alone either way. (Task 3)
5. **A connector restarted between reading and updating.** The revision must be the same in a new process, so it cannot come from Swift's `Hasher`, which changes on each launch. (Task 4)

## Files

| File | Job |
|---|---|
| Create `Sources/DotoCore/DataFolder.swift` | Where the data is, for both programs |
| Create `Sources/DotoCore/SessionPlan.swift` | Types, limits and errors for a planned session |
| Create `Sources/DotoCore/Store+Plan.swift` | Read, create and update a session, each in one transaction |
| Create `Sources/DotoCore/Rules.swift` | The default rules, and loading the file |
| Create `Sources/DotoCore/Connector.swift` | One request line in, one reply line out |
| Create `Sources/doto-mcp/main.swift` | stdin to `Connector` to stdout |
| Create `scripts/connector.sh`, `scripts/connector_check.py` | Check the real program, with no window |
| Create `scripts/connect-claude.sh`, `scripts/duet-skill.sh` | Set-up |
| Modify `Store.swift`, `Database.swift`, `AppModel.swift`, `DotoApp.swift`, `EdgeController.swift`, `Package.swift`, `build.sh`, `e2e.sh` | As each task says |
| Test `SessionPlanTests.swift`, `ConnectorTests.swift` in `Tests/DotoCoreTests/` | |

---

### Task 1: Open a database without changing it

**Files:** Create `DataFolder.swift`, `SessionPlan.swift` (only `PlanError` for now). Modify `Database.swift`, `Store.swift`, `DotoApp.swift:42-47`. Test `StoreTests.swift`.

**Interfaces:**
- Produces: `PlanError`, with the cases in step 3
- Produces: `DataFolder.url: URL` and `DataFolder.database: URL` (static; create nothing)
- Produces: `Store.init(path: String, existing: Bool = false, now:calendar:)`. With `existing: true` the file must be there and its version must equal `migrations.count`
- Produces: `Store.db` and `Store.now` become internal, for Task 2

- [ ] **Step 1: Write the failing tests** in `StoreTests`

```swift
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
```

- [ ] **Step 2: Run `./scripts/test.sh --filter StoreTests`.** Expected: BUILD FAILED, `PlanError` not found.
- [ ] **Step 3: Implement.** Put `enum PlanError: Error, Equatable, LocalizedError` in `SessionPlan.swift` with all the cases below, since later tasks use them. `Database.init` gains `create: Bool = true`, which drops `SQLITE_OPEN_CREATE` when false. `DotoApp.databaseFile()` still creates the folder, then returns `DataFolder.database`.

| Case | Message |
|---|---|
| `notSetUp` | doto has no tasks on this Mac yet. Open doto once, then try again. |
| `differentVersion` | doto and its connector are different versions. Run scripts/install.sh, then restart Claude. |
| `noSuchSession` | That session no longer exists. Call start_export again. |
| `sessionExists(UUID)` | A session with that name exists, with id ‹id›. Read it and use update_session. |
| `outdated` | The session changed since it was read. Nothing was saved. Read it again, plan again, and show the user the new list. |
| `missing([String])` | Every open task must be in the list. Missing: ‹titles›. |
| `repeated(String)` | “‹title›” is in the list twice. |
| `unknownTask(String)` | No open task in this session has the id ‹id›. |
| `duplicate(String)` | “‹title›” is already in this session. Leave it out. |
| `badTitle(String)` | A title must be one line of 1 to 120 characters. This one is not: “‹first 60 characters›”. |
| `tooMany(Int)` | At most 20 new tasks at a time, not ‹n›. |
| `noTasks` | A new session needs at least one task. |

- [ ] **Step 4: Run `./scripts/test.sh`.** Expected: all pass.
- [ ] **Step 5: Commit** "Open the database without creating or migrating it"

---

### Task 2: Read, create and update a session

**Files:** Create `Store+Plan.swift`. Modify `SessionPlan.swift`. Test `SessionPlanTests.swift`.

**Interfaces:**
- Consumes: `Store.db`, `Store.now`, `PlanError`
- Produces:

```swift
public struct NewTask: Equatable, Sendable { public var title: String; public var comment: String? }
public enum PlannedTask: Equatable, Sendable { case existing(UUID, rewording: String?), new(NewTask) }
public struct SessionSnapshot: Equatable, Sendable {
    public var id: UUID, title: String, open: [TaskItem], checked: [String], revision: String
}
extension Store {
    public func snapshot(of session: UUID) throws -> SessionSnapshot
    public func createSession(_ title: String, with tasks: [NewTask]) throws -> SessionSnapshot
    public func update(_ session: UUID, from revision: String, to plan: [PlannedTask]) throws -> SessionSnapshot
}
```

**Decisions:**
- *Revision:* SHA-256 of the JSON array of `[id, title]` for the open tasks in order, first 16 hex characters.
- *Order:* take every row of the session, checked and deleted ones too, by `position, rowid`. Checked and deleted rows stay where they are. The first open slot takes the first existing task of the plan, the second takes the second, and so on. A new task goes directly before the next existing task in the plan, or at the very end if there is none. Then number all rows 1, 2, 3… and write only those that changed. Fractions between positions were rejected: they run out after about 50 insertions in one place.
- *Titles:* trimmed. A rewording equal to the current title counts as unchanged and is not checked against the limits. Session names follow the title rule.
- *Same title:* ignoring case and runs of spaces, but not accents. A new task is compared with every other title in the resulting list.
- *Checks in `update`, in order:* session, revision, then the list. All of it inside one `db.transaction`.
- An empty or blank comment is no comment.

- [ ] **Step 1: Write the failing tests.** Use `Fixture`; helpers `make("a", "b")` (new session with those tasks) and `titles`.

```swift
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
```

The rest, each asserting the exact error **and** that `snapshot` is unchanged:

| Test | Assertion |
|---|---|
| `leavingOutATaskIsRefused` | `.missing(["b"])` |
| `namingATaskTwiceIsRefused` | `.repeated("a")` |
| `aTaskFromAnotherSessionIsRefused`, and a checked one | `.unknownTask` |
| `anyChangeInTheAppMakesTheRevisionOutdated`, for add, check, rename, move, delete | `.outdated` |
| `repeatingAnUpdateAddsNothing` | second identical call gives `.outdated`; task count is unchanged |
| `titlesHaveLimits`: 121 characters, `""`, `"  "`, `"a\nb"`, `"a\u{2028}b"`, as new title, rewording and session name | `.badTitle`; 120 characters pass |
| `atMostTwentyNewTasks` | 20 pass, 21 give `.tooMany(21)` |
| `aNewTaskMayNotRepeatATitle`: `" Open  THE template"` beside `"open the template"`, and two equal new ones | `.duplicate`; `"té"` beside `"te"` passes |
| `aSessionNameIsUsedOnce`: `" my  TASKS "` beside `"My tasks"` | `.sessionExists(id)`; the name of a deleted session passes |
| `aNewSessionNeedsATask` | `.noTasks`, and no session is left behind |

And these, asserting the result:

```swift
@Test func theUsersOwnTitlesAreNotJudged() throws {
    let long = String(repeating: "x", count: 200)
    let s = try make(long, "same", "same")
    let plan = s.open.reversed().map { PlannedTask.existing($0.id, rewording: $0.title) }
    let after = try store.update(s.id, from: s.revision, to: plan)
    #expect(after.open.map(\.title) == ["same", "same", long])
    #expect(after.open.allSatisfy(\.comments.isEmpty))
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
```

- `checkedTasksAreTheLastFifty`: check 51 tasks a minute apart, delete the newest from History; `checked` has 50 titles, newest first, without the deleted one.
- `randomUpdatesNeverLoseATask`: 300 rounds with a seeded generator. Each round shuffles, rewords and inserts at random, and sometimes checks or recovers a task between rounds. After each: the order equals the plan, every original id is present once among open and checked, and each reworded task's last comment is `Was: ` plus its previous title. Finish in under 5 seconds.

- [ ] **Step 2: Run `./scripts/test.sh --filter SessionPlanTests`.** Expected: BUILD FAILED, `snapshot` not found.
- [ ] **Step 3: Implement** the types and the three methods.
- [ ] **Step 4: Run `./scripts/test.sh`.** Expected: all pass. Then remove the "new task goes before the next existing one" rule for a moment and confirm that both the random test and the place test fail; put it back.
- [ ] **Step 5: Commit** "Read, create and update a whole session at once"

---

### Task 3: Rules and connector

**Files:** Create `Rules.swift`, `Connector.swift`. Test `ConnectorTests.swift`.

**Interfaces:**
- Consumes: Task 1's `Store(path:existing:)`, Task 2's methods
- Produces: `Rules.defaults: String`; `Rules.load(from folder: URL) throws -> String`
- Produces: `public final class Connector { public init(folder: URL); public func reply(to line: String) -> String? }`

**Rules.** `load` writes the defaults if the file is missing (`.withoutOverwriting`), returns the defaults if it is blank, and throws "instructions.md could not be read. Save it as plain UTF-8 text." if it is not UTF-8. If the folder does not exist it throws `PlanError.notSetUp`. `defaults` is exactly:

```markdown
# How to plan tasks for doto

Edit this file freely. Claude reads it each time you send tasks to doto.

## Before saving
- Export only when the user asks.
- Read the session first. Never add a task that an open or checked one already covers, even in other words.
- Show the whole session as it would become, and wait for a yes. Mark each task yours, new or reworded, and say when it moved:

    1. Open the abstract template          yours
    2. Paste the primary outcome result    new
    3. Write the one-sentence objective    reworded, was "objective"
    4. Send to co-authors                  yours, was 2nd

## The user's own tasks
- Keep them all. Move one only when the order of work needs it.
- Reword one only when it is vague or too big, and keep its meaning. To split one, reword it as the first step and add the rest.

## Writing a task
- One physical action, starting with a verb.
- About 5 to 15 minutes, with a clear end. Split anything larger.
- In the order they will be done. At most about 12; if there are more, export the first stage and say what is left.
- Details, links and reasons go in the comment, not the title.
- One bigger task is one session. Reuse a session when the work belongs to it.
- No patient-identifiable information.

## Without the doto tools, as in Claude Duet
- Ask what is already in the session.
- Reply with only the new tasks, one per line in a code block, with no numbers and no comments.
```

**Tools.** Every object schema has `additionalProperties: false`, and the connector itself refuses unknown fields. All have `openWorldHint: false`.

| Tool | Input | Description | Hints |
|---|---|---|---|
| `start_export` | none | Call this first whenever the user wants tasks sent to doto, their to-do app, or a doto session planned. Returns the user's rules, which you must follow, and their sessions. | `readOnlyHint: true` |
| `read_session` | `session_id` | Returns a session's open tasks in order, its recently checked tasks, and the revision that update_session needs. Call it before planning around existing tasks. | `readOnlyHint: true` |
| `create_session` | `name`, `tasks: [{title, comment?}]` | Creates a new session with 1 to 20 tasks. Only after the user has seen the list and said yes. | `destructiveHint: false` |
| `update_session` | `session_id`, `revision`, `tasks: [{id, title?} or {title, comment?}]` | Saves the full new order of a session. List every open task by id, adding a title only to reword it, and put new tasks where they belong. Only after the user has seen the list and said yes. | `destructiveHint: true` |

**Results** are one text item holding JSON with sorted keys. `start_export`: `{"rules", "sessions": [{"id", "name"}]}`. The other three: `{"session": {"id", "name"}, "revision", "open": [{"id", "title", "comments": [String]}], "checked": [String]}`. Any refusal is a normal result with `isError: true` and the message as text, so Claude can correct itself. A `comment` beside an `id` is refused with "Comments can only be added to new tasks."

**Protocol.** Open the store for each tool call, never keep it, so a changed version is noticed.

| Request | Reply |
|---|---|
| `initialize` | The client's `protocolVersion` if it is `2024-11-05`, `2025-03-26`, `2025-06-18` or `2025-11-25`, else `2025-11-25`; `capabilities: {"tools": {}}`; `serverInfo` `doto` `1.0`; `instructions` |
| `server/discover` | `supportedVersions: ["2026-07-28"]`, capabilities, `_meta["io.modelcontextprotocol/serverInfo"]`, `instructions`, `ttlMs: 300000`, `cacheScope: "public"` |
| `ping` | `{}` |
| `tools/list`, `tools/call` | As above |
| `params._meta["io.modelcontextprotocol/protocolVersion"]` present and not `2026-07-28` | Error `-32022` "Unsupported protocol version", `data: {supported, requested}` |
| Same, equal to `2026-07-28` | Any result also has `resultType: "complete"`; `tools/list` also has `ttlMs` and `cacheScope` |
| No `id` | No reply |
| Not JSON; JSON but not a request; unknown method; unknown tool | `-32700` with `id: null`; `-32600`; `-32601`; `-32602` |

`instructions`: "doto is the user's to-do app. When they ask to send tasks to doto, or to plan a doto session, call start_export first and follow its rules."

- [ ] **Step 1: Write the failing tests**, through `reply(to:)` only. A helper `call(_ tool: String, _ arguments: [String: Any])` returns the decoded text and `isError`.

| Test | Assertion |
|---|---|
| `bothHandshakesWork` | Each row of the protocol table for `initialize` (known and unknown version) and `server/discover` |
| `aRequestIdComesBackAsItWas` | `7` and `"abc"` |
| `badInputGetsAnErrorNotACrash`, for `""`, `"{"`, `"[]"`, `"null"`, `"{\"id\":1}"`, wrong types for `params`, `arguments` and `tasks` | The code in the table, `isError`, or nil for a blank line |
| `notificationsGetNoReply` | nil for `notifications/initialized`, `notifications/cancelled` and an unknown one |
| `aWholeExport` | `start_export`, `read_session`, `update_session`: the reply equals a fresh `read_session`, and the store has the same order |
| `aReplyIsAlwaysOneLine` | A comment holding newlines, quotes, `é` and an emoji returns intact, and no reply contains `"\n"` |
| `refusalsExplainThemselves` | Each `PlanError` reached through a tool has `isError` true and the exact message |
| `fieldsThatWouldChangeMoreAreRefused`: `done`, `delete`, `comments`, and `comment` beside an `id` | `isError`; the snapshot is unchanged |
| `thereAreExactlyFourTools` | The names, in table order |
| `anUpdatedDatabaseStopsARunningConnector` | One call works; set `user_version` to 99; the next is `differentVersion` and writes nothing |
| `itNeverSetsUpDoto` | An empty folder: every tool gives `notSetUp`, and the folder is still empty |
| `rulesAreReadEachTime` | First call writes the defaults; after an edit the next call returns the edit |
| `aStrangeRulesFileIsLeftAlone` | Blank gives the defaults, UTF-16 gives the error; the bytes are unchanged in both |

- [ ] **Step 2: Run `./scripts/test.sh --filter ConnectorTests`.** Expected: BUILD FAILED, `Connector` not found.
- [ ] **Step 3: Implement** with `JSONSerialization`, options `.sortedKeys` and `.withoutEscapingSlashes`.
- [ ] **Step 4: Run `./scripts/test.sh`.** Expected: all pass.
- [ ] **Step 5: Commit** "Answer Claude's requests with the user's rules and tasks"

---

### Task 4: The program, checked as a real process

**Files:** Create `Sources/doto-mcp/main.swift`, `scripts/connector.sh`, `scripts/connector_check.py`. Modify `Package.swift`, `scripts/build.sh`.

**Interfaces:**
- Consumes: `Connector(folder:)`, `DataFolder.url`, `Rules.load(from:)`
- Produces: `doto.app/Contents/MacOS/doto-mcp`, also in `doto-dev.app`. `doto-mcp --rules` prints the current rules and exits

- [ ] **Step 1: Write `connector_check.py`**, run by `connector.sh` as `/usr/bin/python3 scripts/connector_check.py <path to doto-mcp>` after `build.sh --debug`. It makes a temporary data folder and fills it by launching `doto-dev.app` once with `DOTO_DRIVE=1`, as `e2e.sh` does. Print `ok` or `FAIL` per check and exit 1 on any failure. Whole script under a minute.

| Check | Passes when |
|---|---|
| Restart between calls | `read_session` in one process and `update_session` in another succeeds with that revision |
| Race | 40 rounds: two processes send different updates with the same revision at once. Exactly one succeeds each round, the other says `outdated`, and one task is added per round |
| Kill | 120 rounds: `create_session` with 20 commented tasks, `kill -9` after a random 0 to 40 ms. Every session has 0 or 20 tasks and 20 comments, `integrity_check` is `ok`, and **both** saved and unsaved rounds occurred, or the check fails as proving nothing |
| Clean output | Every stdout line parses as JSON-RPC, stderr is empty, and the process exits within 1 second of stdin closing |

- [ ] **Step 2: Run `./scripts/connector.sh`.** Expected: fails, no `doto-mcp` in the app.
- [ ] **Step 3: Implement.** Add the `doto-mcp` executable target. `main.swift` loops on `readLine()`, writes reply plus `"\n"` with `FileHandle.standardOutput.write`, and ends at end of input. `build.sh` builds the second product and copies it in before `codesign`.
- [ ] **Step 4: Run** `./scripts/connector.sh`, then `codesign --verify --strict dist/doto-dev.app`. Expected: all `ok`; no output from `codesign`.
- [ ] **Step 5: Commit** "Add doto-mcp, the program Claude talks to"

---

### Task 5: The app shows what Claude saved

**Files:** Modify `AppModel.swift`, `EdgeController.swift` (`show`, `.peeking`), `scripts/e2e.sh`. Test `AppModelTests.swift`.

**Interfaces:**
- Produces: `AppModel.ringWillShow()`, which reloads. `EdgeController` calls it when the phase goes from `.hidden` to `.peeking`, not on every move along the edge

- [ ] **Step 1: Write the failing test**

```swift
@Test func theRingCountsTasksAddedByClaude() throws {
    let claude = try Store(path: f.path, existing: true)
    try claude.addTasks(["a", "b"], to: try #require(model.current).id)
    model.ringWillShow()
    #expect(model.current?.openCount == 2)
}
```

- [ ] **Step 2: Run `./scripts/test.sh --filter AppModelTests`.** Expected: BUILD FAILED, `ringWillShow` not found.
- [ ] **Step 3: Implement, then run it again.** Expected: pass.
- [ ] **Step 4: Add an end-to-end section** to `e2e.sh`, before the on-screen part, with fresh data: start the app, type `objective` and `Send to co-authors`, leave. With the app still running, use `doto-mcp` to put `Open the template` first and reword `objective` to `Write the objective`. Then:
  - Open the panel and click the first row: `field` starts with `TEXT Open the template`
  - Press Esc and click the second: `field` starts with `TEXT Write the objective`
  - The database has the comment `Was: objective`
- [ ] **Step 5: Run `./scripts/e2e.sh`.** Expected: "All end-to-end checks passed."
- [ ] **Step 6: Commit** "Refresh the ring when it appears"

---

### Task 6: Connecting Claude, and the documents

**Files:** Create `scripts/connect-claude.sh`, `scripts/duet-skill.sh`. Modify `connector_check.py`, `README.md`, `docs/DESIGN.md`, `CLAUDE.md`.

**`connect-claude.sh`** adds `mcpServers.doto = {"command": "/Applications/doto.app/Contents/MacOS/doto-mcp"}` to `~/Library/Application Support/Claude/claude_desktop_config.json`.
- `DOTO_CLAUDE_CONFIG` points it at another file, for tests. Only then does it skip the two checks below.
- Stops if the connector is not installed ("Run ./scripts/install.sh first."), or if Claude is open ("Quit Claude first, then run this in Terminal."). Test for Claude with `osascript -e 'application id "com.anthropic.claudefordesktop" is running'`; `pgrep -x Claude` does not find it.
- Backs up to `claude_desktop_config.json.before-doto`, writes to a temporary file with the same permissions, then renames it into place.
- Ends by printing `claude mcp add --scope user doto -- /Applications/doto.app/Contents/MacOS/doto-mcp`, for Claude Code in a terminal.

**`duet-skill.sh`** writes `dist/doto-tasks.zip` holding `doto-tasks/SKILL.md`: front matter with `name: doto-tasks` and `description: Use when the user asks for tasks for doto, their to-do app, or to break work into small steps they can tick off.`, then the output of the installed `doto-mcp --rules`.

- [ ] **Step 1: Add failing checks** to `connector_check.py`, on copies in a temporary folder:

| Settings file | Passes when |
|---|---|
| Other settings, another server, `é` in a value, permissions 600 | Only `mcpServers.doto` differs, permissions are still 600, and the backup equals the original byte for byte |
| Already connected | File and backup untouched |
| Missing | Created with only the doto entry |
| Broken JSON, or `mcpServers` is a list | Exit 1, file unchanged |

- [ ] **Step 2: Run `./scripts/connector.sh`.** Expected: the four new checks fail.
- [ ] **Step 3: Implement both scripts, then run it again.** Expected: all `ok`.
- [ ] **Step 4: Update the documents.**
  - `README.md`: a "Plan with Claude" section: connect, what to say, where the rules file is, Duet by pasting. "Tasks stay on this Mac" gains "unless you connect Claude, which then sees the sessions you plan with it."
  - `docs/DESIGN.md`: a "Claude" section with the four tools and the three guarantees (nothing goes missing, the user's changes win, old wording is kept), and the new rows in the code table.
  - `CLAUDE.md`: `./scripts/connector.sh` under Commands; under Rules, "The connector never checks off, deletes, or changes a comment. Every write goes through `Store+Plan`."; under Traps, "Swift's `Hasher` differs on each launch, so a revision made with it fails when Claude restarts the connector."
- [ ] **Step 5: Commit** "Connect Claude, and explain how"

---

### Task 7: Proof with a real Claude, then install

- [ ] **Step 1: Run** `./scripts/test.sh`, `./scripts/connector.sh` and `./scripts/e2e.sh`. Expected: all pass. Keep the output for the report.
- [ ] **Step 2: Let a real Claude use it on throwaway data.** Seed a session `Abstract` with `objective` and `Send to co-authors`. Run `claude -p` with `--model haiku --strict-mcp-config --mcp-config` pointing at the debug `doto-mcp` with `DOTO_DATA_DIR` set, allowing only the four `mcp__doto__` tools. Prompt: "Plan my doto session Abstract: a 250-word congress abstract. I approve your list in advance, so save it." Expected in the database: both original ids still open, `Send to co-authors` after the new writing tasks, at least three new tasks, no title over 120 characters.
- [ ] **Step 3: Run it again** with "Show me the list first." instead of the approval. Expected: nothing was written.
- [ ] **Step 4: Ask Javier before installing.** Then back up the real data folder, run `./scripts/install.sh`, and confirm the task count is the same before and after.
- [ ] **Step 5: Javier** quits Claude, runs `./scripts/connect-claude.sh` in Terminal, reopens Claude, and plans a session that already has tasks. Then he pastes one list from Duet.
