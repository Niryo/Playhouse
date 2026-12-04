# Porting macOS UI cases to the Linux UI suite

The Linux app runs the shared atoms and composites on PlayhouseUI's SwiftCrossUI/GTK4 shim. Each macOS visible UI case gets a hand-written Linux twin that does the same user actions and asserts the same outcomes. When the Linux app misbehaves, fix the Linux product code, not the test. `docs/linux-port-readiness.md` describes the port itself.

## Where things are

- Port `Playhouse/PlayhouseUITests/PlayhouseUITests+CasesNN.swift` into `Playhouse/LinuxUITests/CasesNN.swift` (same NN). Some cases were ported earlier into `CasesCatalog`, `CasesNewTask`, `CasesSchedules`, `CasesStatusSounds`, `CasesTaskTitle`, `CasesTranscript` and `CasesWatchedTurn`. Before porting a case, search `Playhouse/LinuxUITests` for its ID.
- `Playhouse/BridgeTests/LinuxPortCases.json` registers the Linux cases. `ui` lists the GTK cases that pass. CI does not run them; you run the relevant ones locally (see "Which cases to run"). `pending` lists cases that are written but don't pass yet; the GTK runner skips them. `cli` lists the CLI cases that run in Docker, and `installed` lists the installed-package cases.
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
- `scripts/test-linux-core.sh --ui <dir> --case <id>` builds from scratch in a one-shot container. Use it for final confirmation.

## Which cases to run

The GTK UI suite runs locally only; the `Linux core` CI workflow does not run it. As with the macOS UI suite, a task runs only the Linux UI cases relevant to its change, each named with `--case` (or listed to `run-cases.sh`): (1) the cases the task added, edited or moved into `ui`, (2) the cases whose macOS twin or paired CLI case the task edited, and (3) the registered cases that exercise the Linux code, views, shims or helpers the task touched (search `Playhouse/LinuxUITests` for the identifiers, labels, commands and fixtures the change affects). Never run `scripts/test-linux-core.sh --ui <dir>` without `--case` as part of a task; run the whole suite only when the user asks for it. State in the final response which Linux UI cases ran and why each is relevant.

## The SwiftCrossUI fork

PlayhouseUI pins `https://github.com/Niryo/swift-cross-ui` (branch `playhouse-port`) in `Playhouse/Package.swift` and `scripts/linux/Package.resolved`. Change the fork only when the fix belongs in SwiftCrossUI. Run the pull, edit, commit, push and pin bump under `scripts/linux/dev/fork-lock.sh`, so parallel tasks bump the pin one at a time. You don't need to ask before committing, pushing or merging to the fork's `playhouse-port` branch (see "Git write operations" in `AGENTS.md`). Start from the latest `origin/playhouse-port`; if it has commits master doesn't pin yet, your pin bump brings them in, so run the Linux cases they could affect too.

## Product code you are likely to touch

- `Playhouse/UI/Linux/*` (the GTK shims for SwiftUI members), `Playhouse/Atoms/Linux/*`, `Playhouse/LinuxApp/*`, `Playhouse/Platform/LinuxGtk/shim.h` and `scripts/linux/*`.
- The macOS app also compiles the shared code (`Views`, `Atoms`, `Core`), so prefer a fix in the Linux shim. If you change shared code, keep macOS behavior identical. Run `scripts/check-module-boundaries.py` and `scripts/check-atom-composites.py`, and run the affected macOS cases.

## Known pitfalls

- A SwiftCrossUI composite's `body` is flattened into its node's children. A `.inspect(.onCreate)` returned straight from `body` never runs; use `inspectedNode(content) { widget in ... }` (see `GTKDragDrop.swift`).
- `shim.h` is static inline. The dev scripts touch the Swift files that import it when it changes.
- `Platform/LinuxVte/shim.h` (the terminal's VTE helpers) is static inline too, but the dev scripts don't track it: after changing it, touch `LinuxApp/LinuxTerminalPanel.swift`.
- A view's own state change inside a sheet re-lays out the sheet from its root (the fork's `relayOutSheet`). Before that fix such a change never showed, because the sheet is laid out at an unspecified proposal; a sheet whose controls seem to do nothing is worth checking against this first.
- An `onGeometryChange` only reports a finite size: a layout probe can offer an unbounded one, and a width fed back into a frame then grew past what GTK can take (a crash in `setSizeRequest`).
- SwiftCrossUI's focus state doesn't learn that a GTK entry lost the keyboard, so nothing can commit an edit when focus leaves a field. A number field (`AtomTextField(value:format:)`) commits on Return, and the Settings compaction fields commit on Return or on a focus change made through their own focus state.
- A GtkLabel lists its `<a>` links as accessibles of their own, and an accessibility read after a label with listed links left the window aborted the app (`GLib-ERROR` in the AT-SPI cache's `GetItems`). Clearing the label's markup before it leaves doesn't help. The rich label therefore never uses `<a>`: it draws a link as a span in the link color with an underline, shows the pointer cursor over it and opens it on a click with no selection (only web and mail links in a restricted label, as on macOS). Keyboard activation of links and their own accessible entries are the cost.
- GTK owns the main loop, so a Foundation `Timer` never fires in the app. Use main-actor tasks.
- GTK stacks build every row at once, so a row's `onAppear` runs while it is still out of sight. A list that loads its next page when its last row appears uses `onAppearInLazyStack` (macOS: `onAppear`), which on GTK waits until the row scrolls into view.
- GTK gives a new window's first control the keyboard focus, and a focused button takes Return. A `default` shortcut role therefore takes Return before the focused control (but not from a text control), as a macOS default button does.
- A resize handle moves with the edge it drags, so `PHGtkDragStrip` reports offsets in window coordinates (SwiftUI's global drag space); in the handle's own coordinates a drag moved the edge only part of the way.
- A popover opened from another popover (a row's menu in the Scheduled Tasks popover) reports its content relative to the outer popover's surface. `accessible-window.py` places it from its own popup window.
- A sheet's window keeps the keyboard until it is gone, and then `PHDialogFocusReturn` presents its parent again (a desktop window manager does this itself; the test display's doesn't). Wait for a closed sheet's controls to disappear before sending the main window a shortcut.
- Each process on Linux keeps its own copy of UserDefaults, so settings changes travel through `WorkspaceSettings`.
- swift-corelibs Foundation traps when attributes are added to an attributed string while it is being enumerated. It also traps when adjacent runs carry different NSObject-subclass values for one key.
- In GTK's AT-SPI tree, widgets inside a popover read 9 px up and to the left of where they're drawn. `accessible-window.py` corrects for this.
- GTK4 lays text out with unrounded glyph positions. A test that measures text with Pango to compare against the app should call `set_round_glyph_positions(False)` on its context, or a line that fits the app's width may wrap in the measurement.
- An offset child unclips the single-child containers around it, since SwiftUI's offset never clips. A container that must clip (`StackProps.clip`, `clipShape`) is marked with `playhouse_mark_clips`, and the unclipping stops there.
- **Layout reuse.** On GTK a node is laid out again whenever its parent's body runs, so every row of a list its owner rebuilds is laid out again with it. Put a boundary around views the parent rebuilds often: `.equatable()` (a real `EquatableView` on GTK) or `PHReusedWhileUnchanged(key:) { ... }`, which builds its content itself and keeps it while `key` is equal and no `@State` read while building or laying it out has changed. The key must hold every value the content takes from the caller other than states: the body's locals and plain stored properties (see `TranscriptRowInputs`). An environment value a kept subtree must see change has to be Equatable, an object or an optional of one. A per-row lookup that reads a whole collection state (`messages`) makes every row depend on it, so compute it once in the body's row context.
- **Accessibility reads.** `accessible-window.py` reads GTK's cache (`GetItems`) and batches the remaining D-Bus calls. GTK realizes an accessible only when it joins a realized parent or is listed over D-Bus, so a view built off screen and then inserted (a new message) costs one batch per level of its depth on the first read, and each batch waits for the app's main loop between layout passes.
- An X11 popover stays above every window, so an alert or sheet that opens while one shows sits under it with its buttons covered. A popover plugin's `ui.alert` closes its popover first on Linux (`PluginSlot`'s `popoverActions`).
- A SwiftCrossUI stack shares its free room between a wrappable text and a `Spacer` beside it, so a title wraps with room to spare; let the text's stack fill the row instead (`AtomModalHeader`).
- `Platform.services.confirmAlert` and `showErrorAlert` are GTK's native alert dialog, which carries none of the `alert`/`alert-title` identifiers of SwiftUI-style `.alert`s; wait for it with `waitForNativeDialog(_:message:)` and press its buttons with `pressNativeDialogButton(_:closing:)`.
- GTK keeps a disabled button's label sensitive, so a lookup by name (`name:<title>`) finds both and reads the label as enabled. Take the widest match, which is the button itself.
- A capture-phase key controller only sees keys while the focus is inside its widget, so one on a zero-size monitor view never fires; `PHEscapeKeyMonitor` puts its controller on the window while it is mapped.
- Foundation on Linux has no `URLSession` for `file://` and reads no `http` URL with `Data(contentsOf:)` without FoundationNetworking; read a file directly and fetch over HTTP from the test with Python.
- One accessibility read of a big page (the Skills page in the catalog, twice over) takes seconds. A case with many checks reads its elements together with `queryEach(_:)`, one read of the tree, instead of a `waitFor` (at least two reads) each. The per-case limit is 900 seconds (1800 for the two cases that check every catalog page, listed in `scripts/linux/test-visible.sh`).
- After a click closes a GTK popover menu, GTK keeps the closed menu's row under the pointer until the pointer moves: the next click there is lost, and an accessibility read of the newly shown control can report the row's place. Move the pointer away after choosing a menu item (`clickPluginsMenuItem` does), as a person's pointer moves.
- Every SwiftCrossUI modifier that wraps a view (`overlay`, `onHover`, `AnyView`, an `if` in a builder) adds a GTK widget and an accessibility node, and something added to every atom doubles the size of a big page's tree and the time of each read. Debug ▸ Highlight Native Atoms gives a leaf its outline only while it is on and tracks the pointer on the atom's own widget (`phTrackHover`); keep per-atom additions out of the tree while they do nothing.
- Linux Foundation keeps each `UserDefaults` instance's copy of a suite in memory, so two instances of one suite in a process see each other's writes only once they reread the file. A test's suite (`PLAYHOUSE_E2E_DEFAULTS_SUITE`) is one instance per name, as the app's own preferences are; with a new one per read, the window kept Add Plugin mode's bar for seconds after leaving it.
- Leaving Add Plugin mode takes its bar away a moment after the setup page shows, which moves the page up. Wait for the page to settle before clicking in it (`clickPluginCreationContinue` does).
