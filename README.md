# doto

A to-do column that lives behind the right edge of your Mac's screen.

![doto over light, dark and colourful backdrops](docs/preview.png)

- **Hover** the right edge: a ring appears with the number of tasks left. With several displays, that is the edge of your main one, and pushing a little past it works too.
- **Click** it: your tasks slide in. **Move away**: they slide back.
- No Dock icon, no menu bar icon, no account, no network. Tasks stay on this Mac unless you connect Claude, which then gets the names of all your sessions and the contents of those it reads.

| To | Do |
|---|---|
| Add a task | Type and press Return. Paste a list to add every line. |
| Check a task | Click its number. Click again within a second to undo. |
| Edit a task | Click its text. |
| Comment | Hover the task and click the bubble. |
| Reorder | Drag the task. |
| Recover a checked task | Open History (clock icon) and click the arrow. |
| Switch lists | Click ‹ for Sessions. |
| Undo a deletion | Click Undo, or press ⌘Z in an empty field. |
| Open at login, or quit | Right-click the ring, or use ⋯ in Sessions. |

## Build and install

Needs macOS 26 or later and the Xcode Command Line Tools. Full Xcode is not needed.

```bash
./scripts/install.sh
```

This also turns on Open at Login. Run it again to update; your tasks are kept. `./scripts/build.sh` only builds `dist/doto.app`.

## Plan with Claude

Claude can read a session and plan it with you: it adds, reorders and rewords tasks. It cannot check them off or delete them.

To connect it, once: install doto, then quit Claude. Run this from the Terminal app, not from inside Claude:

```bash
./scripts/connect-claude.sh
```

It adds doto to the Claude app's settings, backing them up first, and prints the command for Claude Code. Then open Claude.

After updating doto with `./scripts/install.sh`, restart Claude if it is connected.

| To | Say to Claude |
|---|---|
| Send a plan to doto | "Send this to doto." |
| Plan around tasks you wrote | "Plan my Abstract session in doto." |

- Claude shows the whole session and waits for your yes before saving. That is a rule Claude follows, not something doto enforces. If Claude asks permission to use `create_session` or `update_session`, allow it once rather than always, so that you confirm each save.
- If the panel is open, the changes show after you add or check a task, switch lists, or reopen it.
- A new session is under ‹ Sessions, since the panel keeps showing the current one.
- A reworded task keeps its old text as a "Was: …" comment.

Your rules for planning are in `~/Library/Application Support/doto/instructions.md`, made the first time you use them. Edit the file; Claude reads it each time you send tasks.

Claude sees your rules, the names of all your sessions and, for a session it reads, the open tasks, their comments and the last 50 checked titles. doto cannot recognise patient data: keep it out of session names and of any session you plan with Claude.

### Disconnect

For the Claude app, quit it, then remove `doto` from `mcpServers` in `~/Library/Application Support/Claude/claude_desktop_config.json`.

For Claude Code:

```bash
claude mcp remove --scope user doto
```

### Claude Duet

Duet cannot see doto. Ask it for a doto list, then paste the lines into a session. To teach it your rules, pack them as a skill and upload `dist/doto-tasks.zip`:

```bash
./scripts/duet-skill.sh
```

The skill is a copy: run the script and upload again after editing the rules. Anthropic does not document uploaded skills in Duet, so if it fails there, paste the rules into the chat.

## Test

```bash
./scripts/test.sh
```

```bash
./scripts/e2e.sh
```

```bash
./scripts/connector.sh
```

The second one drives the real app on a fake display with throwaway data. It does not touch your pointer or tasks; three menus flash on screen for a moment. The third checks Claude's connector and the two set-up scripts, also on throwaway data.

## Data

`~/Library/Application Support/doto/doto.sqlite`. To back it up, quit doto and copy the folder.
Deleted items are erased from the file a day after you delete them, the next time you open the panel.

Design decisions and their reasons: [docs/DESIGN.md](docs/DESIGN.md).
