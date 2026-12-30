# doto: design

A to-do column that lives behind the right edge of the main display. Hover the edge, click the ring, work, move away, it is gone.

**Goal:** track tasks during a working block without leaving the document you are in.
**Failure would be:** it opens when you did not ask, it covers a scroll bar, it closes while you type, or it loses a task.
**Not in scope:** sync, due dates, reminders, search, hotkeys.

## Approaches considered

| Option | Verdict |
|---|---|
| Electron / Tauri | Rejected. Reuses the Stitch HTML, but an always-on app should not cost a browser, and non-activating panels need native code anyway. |
| SwiftUI `MenuBarExtra` | Rejected. Adds a permanent menu bar icon; the brief is an icon that appears only on hover. |
| **AppKit panels + SwiftUI content** | Chosen. `NSPanel` can take the keyboard without activating the app, so your document stays the active app and gets focus back on close. |

## Behaviour

**Edge.** doto lives on the right edge of the main display, the one with the menu bar in System Settings > Displays. Change it, or unplug it, and doto moves along. The other displays' edges do nothing. An invisible strip along the edge tells doto when the pointer arrives. The strip ignores the mouse, so clicks and scroll bars under it keep working. No permission is needed. doto listens to every pointer move only from then until the panel is gone: macOS wakes a listening app for each move anywhere on screen, which used to cost about 2% of a CPU core whenever the Mac was in use.

| The pointer is | Within | For |
|---|---|---|
| Against a wall (nothing beyond the edge) | 3 pt | 0.06 s |
| Just before the next display | 12 pt | 0.22 s |
| Just past the edge, on the next display | 150 pt | 0.1 s |

- **Past the edge.** Nothing stops a pointer between two displays, so a push to the edge ends on the next one. That counts as reaching the edge if the pointer came from the main display and no button is held. A pointer on its way elsewhere is through the 150 pt sooner than 0.1 s.
- The ring then waits 0.8 s for the pointer to come back, instead of 0.35 s. If it does not, the ring leaves and stays away until the pointer has been on the main display again. So working on the left side of the next display brings no ring, and doto sleeps meanwhile.
- 40 pt at the top and bottom are ignored (menu bar, hot corners). Nothing triggers while a mouse button is held.
- The ring appears at the pointer's height, 14 pt in from the edge, and follows along the edge. It freezes when you move toward it.

**Panel.** Opens on click. Closes on leaving:

| Pointer | Closes after |
|---|---|
| More than 20 pt outside | 0.08 s |
| Within 20 pt of the border, or just past the edge on the next display | 0.4 s, reversible |
| Button held, or a menu open | does not close |

- The keyboard goes back to your app the moment the panel starts to leave, not when it has gone.
- Unsent text survives closing. Esc closes. Opening doto again from Spotlight shows the panel until the pointer has been in and out.
- macOS plays the slides (Core Animation, from `DotoCore/Slide`), so doto draws nothing while they run. Sliding with SwiftUI laid out every row again on every frame.
- The window never moves; its content slides inside it. Moving the window would show it on the neighbouring display.

- The panel always leaves the same way: from rest, solid, out of sight in about 0.4 s, whatever the pointer's speed. Taking the pointer's speed was tried and read as vanishing.
- **Height.** The panel is at least 420 pt tall, a little more than its width, and grows with its rows until it fills the screen less a margin. Then the list scrolls. The panel's top stays put while it grows, until the bottom runs out of room. If it shrinks from under the pointer, that does not count as leaving.
- **Place in the list.** A task you add takes the list to its end. If Claude added tasks while the panel was closed, the list opens at its top. Otherwise it stays where you left it.
- The window is always as tall as the screen allows, and only the panel inside it changes. Clicks outside the panel pass through.
- The panel grows from the height of the ring that opened it, and shrinks back to it. Turning back mid-slide reverses it from where it is.

**Tasks.** Click to edit and see comments. Check: the row stays struck for 1.1 s (click again to undo), then leaves for History. Drag to reorder. Pasting several lines makes several tasks.
**Sessions.** Create, rename, delete, open. Deleting one keeps its checked tasks in History.
**History.** All checked tasks by day. Recover puts a task back in its session, and brings the session back if it was deleted.
**Deleting** never asks; it offers Undo. Deleted rows are erased from disk the first time the panel opens after 24 h.

## Look

Changes from the Stitch draft, and why:

| Stitch | doto | Reason |
|---|---|---|
| Number and checkbox side by side | One numbered ring | Two controls became one; the ring is also the edge icon and the progress mark |
| Borders on every row, bar and field | Space and one wash on the focused row | Fewer lines, clearer focus |
| Header says "Sessions" | Header says which session you are in | You always know where you are |
| Checked tasks stay in the list | They leave for History | The list is only what is left |
| Alata + Instrument Sans | SF Pro | Native optical sizing, nothing to bundle |
| All / Today / Earlier filters | Day headings | Same information, no control |
| `#5300B7` on lavender surfaces | Violet to act, with light blue and pink as light | Three colours, each with one job |

**Colour.** Violet: what you can act on. Light blue to violet to pink: progress, and the edge of the field you are typing in. Violet to pink: done, and the Add button. Light blue never sits under a white tick, where it would be too pale. Two still glows, light blue at the top left and pink at the bottom right, tint the glass; they go away with Reduce Transparency and Increase Contrast.

**Motion.** Springs, critically damped, except small marks that answer a click.

| Moment | What moves | Why |
|---|---|---|
| Add | The arrow flies up, the dashed ring turns, the task rises from the field and lights up once. Pasted lists light up row by row | Shows where the text went |
| Check | The ring fills and throws six dots, the line is drawn through the words | The one satisfying act in a to-do list |
| Delete, or checked task leaving | The row blurs and shrinks toward the edge | Shows it left, and which one |
| Last task done | A large tick with the same burst | Rare, so it may celebrate |
| Hover an icon | Bin shakes, clock and recover turn back, bubble and pencil hop, chevron leans | Hints at what the button does |

Not animated on purpose: typing, switching rows while editing, scrolling, and anything that loops. Reduce Motion swaps slides for fades and drops the dots, turns and shakes.

## Claude

Claude plans sessions through `doto-mcp`, a program inside `doto.app` that the Claude app and Claude Code start when needed. It talks over stdin and stdout and has no network code. `scripts/connect-claude.sh` adds it to the Claude app. Claude Duet cannot use it: `scripts/duet-skill.sh` packs the rules as a skill, and you paste the tasks.

| Tool | Does |
|---|---|
| `start_export` | Returns your rules and the names of your sessions |
| `read_session` | Returns one session: open tasks with comments, the last 50 checked titles, and a revision code |
| `create_session` | Makes a session with 1 to 20 tasks |
| `update_session` | Saves the new order of a session, with new and reworded tasks |

The connector enforces three things, whatever Claude asks:

- **Nothing goes missing.** Every open task must be in the new order, once. No tool checks off or deletes a task, or changes a comment.
- **Your changes win.** If you added, checked, deleted, moved or reworded a task since Claude read the session, nothing is saved.
- **Old wording is kept.** A reworded task gets the comment "Was: …".

Waiting for your yes before saving is a rule Claude follows, from `instructions.md` in the data folder. doto does not enforce it.

Claude sees what it needs to plan: the rules, all session names, and the sessions it reads. Keep patient data out of those.

## Code

| Part | Job |
|---|---|
| `DotoCore/EdgeTracker` | Pure state machine: pointer + time in, phase out. Also says when it needs every pointer move |
| `DotoCore/Slide` | Pure spring: where the ring or panel is at any time |
| `DotoCore/PanelGeometry` | Where the ring and panel go on a display |
| `DotoCore/Store` | SQLite: WAL, foreign keys, versioned migrations |
| `DotoCore/AppModel` | State and actions the views use |
| `DotoCore/DataFolder` | Where the data is, for the app and the connector |
| `DotoCore/SessionPlan` | Types, limits and errors for a planned session |
| `DotoCore/Store+Plan` | Read, create and update a session, each in one transaction |
| `DotoCore/Rules` | The default rules, and loading your file |
| `DotoCore/Connector` | One request line in, one reply line out |
| `doto-mcp/` | stdin to `Connector` to stdout |
| `doto/` | Windows, views, pointer monitor |

Data: `~/Library/Application Support/doto/doto.sqlite`. The file stays on this Mac; what Claude reads through the connector is sent to Claude. `DOTO_DATA_DIR` overrides it for testing.

## Proof required

1. Unit tests on the tracker, geometry, store, model and colour contrast, each seen to fail first.
2. The real app driven end to end, with screenshots in light and dark.
3. Data survives a kill, not just a quit.
4. Idle CPU and memory measured.
