# doto: design

A to-do column that lives behind the right edge of the screen. Hover the edge, click the ring, work, move away, it is gone.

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

**Edge.** A passive pointer monitor watches the right edge. No invisible window sits on the edge, so scroll bars keep working. No permission is needed.

| Edge type | Trigger strip | Dwell |
|---|---|---|
| Wall (nothing beyond it) | 3 pt | 0.06 s |
| Shared with another display | 12 pt | 0.22 s, so crossing to the next display does nothing |

- 40 pt at the top and bottom are ignored (menu bar, hot corners). Nothing triggers while a mouse button is held.
- The ring appears at the pointer's height, 14 pt in from the edge, and follows along the edge. It freezes when you move toward it.

**Panel.** Opens on click. Closes on leaving:

| Pointer | Closes after |
|---|---|
| More than 20 pt outside | 0.12 s |
| Within 20 pt of the border | 0.4 s, reversible |
| Button held, or a menu open | does not close |

- The keyboard goes back to your app the moment the panel starts to leave, not when it has gone.
- Unsent text survives closing. Esc closes. Opening doto again from Spotlight shows the panel until the pointer has been in and out.
- The window never moves; its content slides inside it. Moving the window would show it on the neighbouring display.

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
| `#5300B7` on lavender surfaces | Violet as the only accent, on neutral glass | Colour then always means "done" or "act" |

Motion is springs only, critically damped, except the ring's small overshoot as it leaves the edge. Reduce Motion swaps slides for fades.

## Code

| Part | Job |
|---|---|
| `DotoCore/EdgeTracker` | Pure state machine: pointer + time in, phase out |
| `DotoCore/PanelGeometry` | Where the ring and panel go on a display |
| `DotoCore/Store` | SQLite: WAL, foreign keys, versioned migrations |
| `DotoCore/AppModel` | State and actions the views use |
| `doto/` | Windows, views, pointer monitor |

Data: `~/Library/Application Support/doto/doto.sqlite`, on this Mac only. `DOTO_DATA_DIR` overrides it for testing.

## Proof required

1. Unit tests on the tracker, geometry, store, model and colour contrast, each seen to fail first.
2. The real app driven end to end, with screenshots in light and dark.
3. Data survives a kill, not just a quit.
4. Idle CPU and memory measured.
