# Claude connector: design

Status: approved by Javier on 2026-12-27; built on feat/claude-connector, not yet installed.

**Why:** Javier plans in Claude, then has to carry the steps into doto by hand. He also writes tasks in doto first and asks Claude to plan around them, so Claude must build on what is there, not repeat it.
**Goal:** say "send this to doto" and get small, tickable tasks in the right session, fitted around the ones already there.
**Failure would be:** tasks arrive vague, twice, in the wrong session or without being asked for; or a task Javier wrote is lost or reworded beyond recognition.
**Not in scope:** an online relay, checking off or deleting tasks, changing existing comments, moving tasks between sessions, live refresh of an open panel, any change to doto's look.

## What happens

**Claude Mac app and Claude Code**
1. You ask to send a plan to doto, or to plan a session you have started.
2. Claude fetches your rules and session names, then reads the tasks in the session it will use.
3. Claude shows the whole session as it would become, and waits for your yes:

```
Abstract for the congress
1. Open the abstract template          yours
2. Paste the primary outcome result    new
3. Write the one-sentence objective    reworded, was "objective"
4. Send to co-authors                  yours, was 2nd
```

4. Claude saves it. It is there the next time you open the panel. If the panel is already open, it shows after you add or check a task, switch lists, or reopen it. The number on the ring is right the next time the ring appears.

**Claude Duet**
1. You ask for a doto list.
2. Duet replies with plain lines, one task each, no comments.
3. You open the session in doto and paste. This already works.

Duet cannot see doto. To avoid repeats, tell it what you already have. Pasted tasks go to the end; reorder them by dragging.

## Approaches

| Option | Trade-off | Verdict |
|---|---|---|
| **Local connector, paste from Duet** | Direct from the Mac app; one manual step from Duet; tasks stay local to doto | Chosen by Javier |
| Online relay for both | No paste, but tasks leave the Mac and there is a service to run | Rejected |
| Duet clicks through doto | Beta, and the hover panel is a fragile target | Rejected |

## The connector

`doto-mcp`: a small Swift program inside `doto.app` that Claude starts when needed. It speaks MCP over stdin and stdout, has no network code and no dependencies.

| Tool | Does |
|---|---|
| `start_export` | Returns the current rules, and the names and ids of sessions. Its description tells Claude to call it first |
| `read_session` | Returns one session: open tasks in order with their comments, the titles of its last 50 checked tasks so finished work is not proposed again, and a revision code |
| `create_session` | Makes a new session with 1 to 20 tasks, each with an optional comment |
| `update_session` | Takes the revision code and the full new order of the session. Each line is an existing task (by id, with new wording if it changes) or a new task |

Checks made by the connector, not left to Claude:
- **Nothing can go missing.** `update_session` is refused unless every open task is in the new order exactly once.
- **Your changes win.** If the open tasks changed since Claude read them, because you added, checked, moved or reworded one, the update is refused and Claude must read again. This also stops a retry from adding tasks twice.
- **Your wording is kept.** When a task is reworded, the old text is saved as a comment on it: "Was: …".
- All or nothing: each call is one transaction.
- At most 20 new tasks per call. A title that is new or reworded is one non-empty line of at most 120 characters.
- A new task with the same title as an open one is refused, ignoring case and spacing. Tasks that say the same in other words are for Claude to spot, following the rules.
- A new session with the name of an existing one is refused, and Claude is given the existing id.
- There is no tool to check off or delete tasks, or to change existing comments.
- It never creates or migrates the database. If doto has not been opened yet, or the versions differ, it says so and writes nothing.

Checked tasks keep their place, so one recovered from History returns to about where it was.

Waiting for your yes in step 3 is a rule Claude follows, not something the connector can enforce.

## The rules file

`~/Library/Application Support/doto/instructions.md`. Written with the defaults on first use, never overwritten. Read on every export, so an edit applies at once.

Defaults:
- Export only when asked. Show the whole session, marking each task yours, new, moved or reworded, and wait for a yes.
- After saving, say which session the tasks went to.
- Read the session first. Never add a task that an open or checked one already covers.
- Keep the user's tasks. Move one only when the order of work needs it.
- Reword one only when it is vague or too big, and keep its meaning. To split one, reword it as the first step and add the rest.
- One physical action per task, starting with a verb.
- About 5 to 15 minutes each, with a clear end. Split anything larger.
- In the order they will be done. At most about 12; if there are more, export the first stage and say what is left.
- Details, links and reasons go in the comment, not the title.
- One bigger task is one session. Reuse a session when the work belongs to it.
- No patient-identifiable information.
- Without the doto tools (Duet): reply with one task per line in a code block and no comments.

## Installing

- `install.sh` puts `doto-mcp` inside the app, so both always have the same version.
- `scripts/connect-claude.sh`, run by Javier once with Claude closed, adds one entry to Claude's desktop settings file. It backs the file up first and leaves every other setting as it was. It also prints the command for Claude Code.
- `scripts/duet-skill.sh` packs the current rules as a skill to upload. That is a copy: run it again after editing the rules. Anthropic does not document uploaded skills in Duet, so if it fails there, paste the rules into the chat instead.

A double-click extension (`.mcpb`) was considered. It would carry its own copy of the connector, which falls behind when doto is updated.

## Privacy

Session names and the rules go to Claude when you export. So do the open tasks, comments and recent checked titles of a session Claude reads, one session per call. The rest of History is never sent. The connector cannot recognise patient data, so keep it out of tasks and comments in any session you plan with Claude.

## Code

| Part | Change |
|---|---|
| `DotoCore/Store` | Methods to read a session with its revision, create one with tasks, and apply a new order; and a way to open without migrating |
| `DotoCore/Connector` | Requests in, replies out. No input or output of its own, so it can be tested |
| `Sources/doto-mcp` | Reads stdin, writes stdout |
| `DotoApp.swift` | The database path moves to `DotoCore`, so both programs share it |
| `Package.swift`, `build.sh` | Build and bundle the second program |

No schema change. The work starts from `main` in its own worktree, since other sessions also use this folder.

The connector answers both the older MCP handshake (`initialize`) and the 2026-07-28 one (`server/discover`), since it is not known which one the Claude app uses.

## Proof required

1. Unit tests, each seen to fail first: every check above, a failure halfway leaving nothing behind, malformed input, both handshakes.
2. The real program driven over stdin and stdout with `DOTO_DATA_DIR` set, while the test app is running on the same data; the tasks then appear in the panel.
3. Two updates at the same moment, one killed midway, and one sent after a task was changed in the app: no lost, partial or duplicate tasks.
4. Many random reorders with insertions and rewordings: every original task is still there, in the order asked for, with its old wording in a comment if it was reworded.
5. `connect-claude.sh` run on a copy of a settings file: only one entry changes.
6. By Javier: one real export into a session that already has tasks, from the Claude Mac app, and one paste from Duet.
