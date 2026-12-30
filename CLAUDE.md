# doto

Native macOS app: SwiftUI views in AppKit panels, SQLite storage, no dependencies. Read `docs/DESIGN.md` before changing behaviour or look.

## Commands
- `./scripts/test.sh`: unit tests. Add `--filter Name` for one suite.
- `./scripts/e2e.sh`: drives the real app off-screen. Run it after any change in `Sources/doto/`.
- `./scripts/connector.sh`: checks the real `doto-mcp` and the set-up scripts. Run it after any change to the connector or those scripts.
- `./scripts/install.sh`: builds, replaces `/Applications/doto.app`, opens it, turns on Open at Login.
- `./scripts/build.sh`: release app in `dist/`. `--debug` builds the drivable `doto-dev.app`.

Use the scripts, not bare `swift build`. This Mac has no Xcode, and `@State` does not compile against the macOS 27 SDK without it; `scripts/env.sh` picks the 26 SDK.

## Rules
- Logic goes in `DotoCore`, which must not import AppKit or SwiftUI. Write the failing test first.
- `EdgeTracker` stays pure: time and positions in, phase out.
- Views never write to the store. `AppModel` writes, then reloads.
- The connector never checks off, deletes, or changes a comment. Every write goes through `Store+Plan`.
- Change the schema only by appending to `Store.migrations`. Never edit an existing entry.
- Never run a test build against the real data folder. Set `DOTO_DATA_DIR`.
- Violet means "act here". Light blue, violet, pink is progress; violet to pink is done. Colours come from `Palette`, which has contrast tests.

## Traps already hit
- The invisible test display hides real bugs: macOS neither scrolls there nor cuts animations short. Check slides and scrolling with `DOTO_DRIVE=onscreen`, as the end of `e2e.sh` does.
- A window taken off screen and put back does not animate until the next turn. `EdgeWindow.leave` waits for it, or the panel vanishes.
- A driven test build must never take the keyboard, or it eats what the user types. `PanelWindow.canBecomeKey` prevents it.
- `NSScreen.main` is the screen with the keyboard, not the main display. That is `NSScreen.screens.first`, which `EdgeTracker` calls home.
- Never keep a `mouseMoved` monitor while nothing is on screen. Each move anywhere wakes doto. `Tripwire` waits instead, and `EdgeTracker.needsEveryMove` decides.
- Slide windows' content with `EdgeWindow.play`, not SwiftUI `offset`: that lays out every row on every frame.
- Animate window content, never window frames: a moving window shows on the display to the right.
- SwiftUI can repeat an old animated `scrollTo` the next time its scroll view changes size, even after the panel was closed. So `TaskList` scrolls to the top once every row fits.
- Settle layout before starting a slide, or text reflows on its way in.
- doto is never the active app. Without `allowsWindowActivationEvents`, the first click on a row is swallowed.
- A menu takes the release of the click that opened it, so the next click is ignored. `menuDidClose` handles this.
- SwiftUI's button swallows the right click on the ring. `RingWindow.sendEvent` opens the menu itself.
- Never swap a text field with `if`/`else` as screens change. For a moment both can hold the cursor, and typing into the one leaving is lost.
- A focused text field selects all its text, so the next key would erase it. `PanelWindow.makeFirstResponder` handles this.
- Swift's `Hasher` differs on each launch, so a revision made with it fails when Claude restarts the connector.
