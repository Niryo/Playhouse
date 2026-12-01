# Porting macOS UI cases to the Linux UI suite

The Linux app runs the shared atoms and composites on PlayhouseUI's SwiftCrossUI/GTK4 shim. Each macOS visible UI case gets a hand-written Linux twin that does the same user actions and asserts the same outcomes. When the Linux app misbehaves, fix the Linux product code, not the test. `docs/linux-port-readiness.md` describes the port itself.

## Where things are

- Port `Playhouse/PlayhouseUITests/PlayhouseUITests+CasesNN.swift` into `Playhouse/LinuxUITests/CasesNN.swift` (same NN). Some cases were ported earlier into `CasesCatalog`, `CasesNewTask`, `CasesSchedules`, `CasesStatusSounds`, `CasesTaskTitle`, `CasesTranscript` and `CasesWatchedTurn`. Before porting a case, search `Playhouse/LinuxUITests` for its ID.
- `Playhouse/BridgeTests/LinuxPortCases.json` registers the Linux cases. `ui` lists the GTK cases that pass, and CI runs them. `pending` lists cases that are written but don't pass yet; the GTK runner skips them. `cli` lists the CLI cases that run in Docker, and `installed` lists the installed-package cases.
- `scripts/check-test-parity.py` fails when a Linux case is in neither `ui` nor `pending`, or when its contract line differs from the macOS one. `--require-linux` is the final gate: it fails while any case is pending or any contract lacks a Linux case.

## Finishing a case

1. Copy the macOS `// case-contract: <id> | <expectation>` line verbatim directly above `func <id>() throws {`. Then add `"<id>": { try $0.<id>() },` to the file's `static let casesNN` table.
2. Translate the APIs and keep the intent. The case has to do the same user actions and assert the same IDs, text, values, persisted state and order as macOS. Don't weaken a case. Only the existing provider fixtures (`scripts/fixtures/*`) may simulate anything, and you may extend them.
3. Typecheck, run the case in Docker, fix it and repeat until it passes. Then move its ID from `pending` to `ui` in `LinuxPortCases.json` and check that `python3 scripts/check-test-parity.py` passes.
4. A macOS-only step (Dock, menu bar, NSWindow tabbing, app bundles) asserts its Linux counterpart where one exists, such as the window title, the `.desktop` icon asset or the GTK window. If there is none, leave the case unported and record the reason in your task.

## The Linux test API

Read `Playhouse/LinuxUITests/LinuxUIRunner.swift` and the `LinuxUISupport*.swift` files. `LinuxUIFixture` mirrors the macOS `PlayhouseUITests` helpers under the same names where it can:

- **Launch:** `launchApp(defaultParent:environmentOverrides:)` (call it explicitly, as on macOS), `relaunchApp()`, `terminateApp()` and `restartAppAndDaemon()`. Set the provider fixtures before launch with `codexFixtureExecutable`, `claudeFixtureExecutable` and `openCodeFixtureExecutable`, or with `makeCodexFixture`, `codexFixture(named:)`, `installClaudeFixtureExecutable(named:)`, `installCodexFixtureExecutable(named:)` and `installOpenCodeFixture`. `fixture.root` has the macOS `WorkspaceFixture` layout and every fixture that `scripts/install-ui-provider-fixtures.sh` installs.
- **CLI:** `runCLI(_:expectedStatus:extraEnvironment:)` returns the whole response, `cli(_:)` returns the `result` object, and `cliEnvelope` returns the envelope. Store helpers: `taskRecord(id:)`, `taskRecord(named:)`, `taskID(named:)`, `tasksFromBoardList()`, `createTaskFixture`, `waitForStatus`, `assertCLIError`, `diagnosticEvents()`, `jsonLines` and `runGit*`.
- **UI:** `waitFor(id, containing:, timeout:, matching:)` returns an `AccessibleElement`, with `name`, `label`, `value` (the macOS AXValue), `help`, `text`, `placeholder`, `bounds` (in screen pixels), `enabled`, `selected` and `checked`. An ID ending in `*` matches a prefix. Also `query` (nil when absent), `queryAll`, `waitForAbsence` and `waitUntil`.
- **Input:** `click`, `click(_:atX:y:)`, `rightClick`, `doubleClick`, `hover`, `moveMouseAway`, `drag`, `scroll(over:clicks:)`, `scrollUp/Down(over:until:)`, `keys(...)` (X keysyms, where macOS ⌘ maps to ctrl), `type`, `replaceText(in:with:)`, `clipboard` and `setClipboard`.
- **Evidence:** use `attach(name)` and `attach(name, elementID:)` where macOS attaches screenshots.
- **Identity and geometry:** a Linux pixel is a macOS point. Keep the macOS numbers. Where GTK font metrics make a size differ, assert the intent (relative layout, order, containment) and say so in a short comment. GTK exposes an atom's AXValue as the accessible description.

To port a macOS helper, print its body first with `scripts/linux/dev/mac-helper.py <name>...`.

## The development loop (`scripts/linux/dev`)

Each worktree gets its own Docker container (`playhouse-linux-dev-<key>`) and build-cache volume. The first command creates them and does a cold build; after that, builds are incremental. The worktree is mounted read-only, and every build copies it into the container.

- `scripts/linux/dev/typecheck.sh Cases05.swift[,Cases06.swift]` typechecks the runner on macOS in seconds. It compiles only the named case files.
- `scripts/linux/dev/run-cases.sh [-j 2] [-f CasesNN.swift] test_a [test_b ...]` builds the app, CLI and daemon in the container, compiles the runner and runs each case. It prints one line per case; full logs go to `/tmp/playhouse-linux-dev/<key>/logs/<case>.log`. Copy artifacts out with `docker cp <container>:/ui-results/<case without test_>/<file> /tmp/...`; they include window captures, `failure-window.png` and `app.log`. When `waitFor` fails, the log has the accessibility subtree of its last match.
- `PHS=<n> scripts/linux/dev/sandbox.sh start` starts a persistent app session with isolated data and the full fixture root, which is much faster than full runs for debugging. `PHS=<n> scripts/linux/dev/sandbox.sh x '<cmd>'` runs a command as the app user, with `$CLI`, `$APP`, `$FIX` and `DISPLAY` set. `PHS=<n> scripts/linux/dev/ax.sh <id> [--tree|--all]` reads the accessibility tree. Run `stop` when you're done.
- `scripts/linux/dev/down.sh` removes the worktree's container and volume when the task ends.
- Scripts clean up after themselves: `run-cases.sh` deletes its build snapshot even when interrupted, `sandbox.sh stop` deletes the sandbox, and the one-shot containers of `scripts/test-linux-core.sh` and the packaging scripts are removed with their volumes. Image builds go through `scripts/linux/docker-cleanup.sh`, which deletes the image a rebuild replaces. The container and volume carry the worktree path in the `com.playhouse.worktree` label, so starting any worktree's container removes those of worktrees that no longer exist, even if `down.sh` never ran. Every Docker object Playhouse creates carries the `com.playhouse` label, so `docker ps -a --filter label=com.playhouse` lists them.
- `scripts/test-linux-core.sh --ui <dir> --case <id>` is the CI path. Use it for final confirmation.

## The SwiftCrossUI fork

PlayhouseUI pins `https://github.com/Niryo/swift-cross-ui` (branch `playhouse-port`) in `Playhouse/Package.swift` and `scripts/linux/Package.resolved`. Change the fork only when the fix belongs in SwiftCrossUI. Run the pull, edit, commit, push and pin bump under `scripts/linux/dev/fork-lock.sh`, so parallel tasks bump the pin one at a time.

## Product code you are likely to touch

- `Playhouse/UI/Linux/*` (the GTK shims for SwiftUI members), `Playhouse/Atoms/Linux/*`, `Playhouse/LinuxApp/*`, `Playhouse/Platform/LinuxGtk/shim.h` and `scripts/linux/*`.
- The macOS app also compiles the shared code (`Views`, `Atoms`, `Core`), so prefer a fix in the Linux shim. If you change shared code, keep macOS behavior identical. Run `scripts/check-module-boundaries.py` and `scripts/check-atom-composites.py`, and run the affected macOS cases.

## Known pitfalls

- A SwiftCrossUI composite's `body` is flattened into its node's children. A `.inspect(.onCreate)` returned straight from `body` never runs; use `inspectedNode(content) { widget in ... }` (see `GTKDragDrop.swift`).
- `shim.h` is static inline. The dev scripts touch the Swift files that import it when it changes.
- `Platform/LinuxVte/shim.h` (the terminal's VTE helpers) is static inline too, but the dev scripts don't track it: after changing it, touch `LinuxApp/LinuxTerminalPanel.swift`.
- A view's own state change inside a sheet re-lays out the sheet from its root (the fork's `relayOutSheet`). Before that fix such a change never showed, because the sheet is laid out at an unspecified proposal; a sheet whose controls seem to do nothing is worth checking against this first.
- An `onGeometryChange` only reports a finite size: a layout probe can offer an unbounded one, and a width fed back into a frame then grew past what GTK can take (a crash in `setSizeRequest`).
- GTK owns the main loop, so a Foundation `Timer` never fires in the app. Use main-actor tasks.
- GTK stacks build every row at once, so a row's `onAppear` runs while it is still out of sight. A list that loads its next page when its last row appears uses `onAppearInLazyStack` (macOS: `onAppear`), which on GTK waits until the row scrolls into view.
- GTK gives a new window's first control the keyboard focus, and a focused button takes Return. A `default` shortcut role therefore takes Return before the focused control (but not from a text control), as a macOS default button does.
- A resize handle moves with the edge it drags, so `PHGtkDragStrip` reports offsets in window coordinates (SwiftUI's global drag space); in the handle's own coordinates a drag moved the edge only part of the way.
- A popover opened from another popover (a row's menu in the Scheduled Tasks popover) reports its content relative to the outer popover's surface. `accessible-window.py` places it from its own popup window.
- A sheet's window keeps the keyboard until it is gone, and then `PHDialogFocusReturn` presents its parent again (a desktop window manager does this itself; the test display's doesn't). Wait for a closed sheet's controls to disappear before sending the main window a shortcut.
- Each process on Linux keeps its own copy of UserDefaults, so settings changes travel through `WorkspaceSettings`.
- swift-corelibs Foundation traps when attributes are added to an attributed string while it is being enumerated. It also traps when adjacent runs carry different NSObject-subclass values for one key.
- In GTK's AT-SPI tree, widgets inside a popover read 9 px up and to the left of where they're drawn. `accessible-window.py` corrects for this.
- **Chat slowdown.** While a chat turn runs, the GTK app re-lays out the whole conversation subtree on every state change, and each turn gets slower as the transcript grows (about 23, 36, 47 and 63 seconds for turns 1–4). AT-SPI queries also slow from about 0.5 s to 15–25 s while turns run. Cases with many chat turns are blocked until that is fixed.
