# Linux port readiness

The Linux port uses the same Swift core as the macOS app and draws its atoms with Playhouse's SwiftCrossUI fork and GTK4. Ubuntu arm64 Docker builds the CLI, daemon, desktop app, and atom capture tool. The desktop app runs the same composites as the macOS app (the board, task conversation and chat, settings, Plugin Catalog); there are no Linux-only composites. The remaining parity gates are in progress.

## Modules

The code sits in four layers. Each layer depends only on the layers below it:

```
Playhouse (platform app entry point)
  └─ PlayhouseViews (Playhouse/Views)   composites: board, conversation, settings, skills/rules/MCP, plugin host
       └─ PlayhouseAtoms (Playhouse/Atoms)   the atoms plugins compose, and the native-view seams
            └─ PlayhouseUI (Playhouse/UI)   PH… types and platform-backed shims
                 └─ PlayhouseCore (Playhouse/Core)   Foundation only: models, store, bridge, providers, plugin runtime
```

`Playhouse/Package.swift` declares the modules. The macOS Xcode app links all four layers and builds with `SWIFT_PACKAGE_NAME = playhouse`. Linux compiles all four layers: PlayhouseCore, the SwiftCrossUI-backed PlayhouseUI (`UI/Linux`), the atoms that have a Linux implementation, and every composite in PlayhouseViews. Both platforms build the CLI and daemon from the same PlayhouseCore.

| Module | May import | Holds |
| --- | --- | --- |
| PlayhouseCore | Foundation, FoundationNetworking, Dispatch, Observation, GRDB. CryptoKit, JavaScriptCore, Security, CoreServices, OSLog and notify only under `#if canImport(...)`. The C library only in `Core/Platform/POSIX.swift`. | Board and task models, the GRDB store, the bridge and CLI command catalog, the Claude/Codex/OpenCode providers, the plugin runtime and services, `PlatformServices`, `POSIX`, `Hashing` |
| PlayhouseUI | Foundation, Observation, PlayhouseCore. SwiftUI, AppKit and their helpers only inside `#if canImport(SwiftUI)` / `#if os(macOS)` (all of `UI/SwiftUI`). | `PH…` typealiases (`PlayhouseUITypes.swift`), shims for what SwiftCrossUI lacks (`PlayhouseUIShims.swift`, `MacViewShims.swift`, `MacInteractionShims.swift`), platform text types, `PHScrollSurface`, and the neutral `PHIcon` and `PHMaterial` (`UI/Neutral`, which also build on Linux) |
| PlayhouseAtoms | Foundation, Observation, PlayhouseCore, PlayhouseUI | The atom views, `AtomRegistry`, Markdown rendering, and `NativeViews` |
| PlayhouseViews | The same, plus PlayhouseAtoms | Every composite: the task card, Kanban board and columns, Done archive, composer, task conversation and transcript, Agents info, Token Stats, settings, skills, rules and MCP pages, repository chips, plugin host and built-in plugins, Plugin Catalog |
| App | Anything | `PlayhouseApp`, windows and menus, `MacPlatformServices`, the AppKit native views (`App/NativeViews`), the SwiftTerm terminal, the Monaco diff editor, the updater UI |

## Rules and how they are enforced

- **Imports and dependency direction.** `scripts/check-module-boundaries.py` checks every Swift file's imports against the table above. It also checks the target dependencies in `Package.swift`. It runs as the first build phase of the Xcode app target, in `scripts/test-e2e.sh`, and in the `Module boundaries` job of `.github/workflows/linux-core.yml`.
- **No SwiftUI in Core.** PlayhouseCore builds with `-module-alias` flags that redirect `AppKit`, `SwiftUI` and `SwiftData` to modules that don't exist, so an accidental import fails to compile. Combine can't be aliased this way, because Foundation loads it on macOS. The lint catches Combine instead.
- **No AppKit or SwiftUI names in atoms and composites.** The lint rejects these in `Playhouse/Atoms` and `Playhouse/Views`:
  - `import SwiftUI`;
  - AppKit types (`NSView`, `NSColor`, `NSPasteboard`, `NSWorkspace`, …);
  - `NSViewRepresentable` and `NSHosting…`;
  - SF Symbol names written as `systemName:`/`systemImage:` or as icon literals in atom props;
  - the SwiftUI modifiers SwiftCrossUI lacks: `.contextMenu`, `.shadow`, `.onHover`, `.mask`, `.continuous` corners and materials. Composites use the `ph…` shims (`.phContextMenu`, `.phShadow`, `.phOnHover`, `.phMask`, `PHRoundedRectangle.phContinuous`, `.phMaterialBackground`). A port reimplements the shims once instead of every call site.
- **Composites are made of atoms.** Every view in `Playhouse/Views`, and the app's ordinary UI (the Plugins menu, the terminal panel's chrome, the updater's settings and release notes), is composed of the atoms in `Playhouse/Atoms` and styled only through their props, so a port reimplements the atoms (and the `ph…` shims) once and every composite follows. `scripts/check-atom-composites.py` rejects raw views an atom stands for (`PHText`, `PHHStack`, `PHVStack`, `PHZStack`, `PHButton`, shapes, controls), styling modifiers and raw colors there, with a short allowlist naming each native exception. It runs beside the module boundary lint: in the app's first build phase, in `scripts/test-e2e.sh` and in the `Module boundaries` CI job. See "Composites" in `Playhouse/Core/Plugins/README.md`.
- **No SwiftData, ObservableObject or Combine** anywhere in the app. The lint checks this too. Models and view models use `@Observable`. `ModelQuery` replaces `@Query`. `View.onNotification` replaces Combine's NotificationCenter publishers.
- **Linux builds.** `scripts/test-linux-core.sh` builds PlayhouseCore, PlayhouseUI, and the SwiftPM CLI and daemon products, checks CLI help, and runs the PlayhouseCore tests. Add `--bridge --case <id>` to exercise a shared bridge contract with the compiled Linux daemon, isolated GRDB store, and committed Git fixtures. On Apple Silicon, run these commands using Colima's native arm64 Docker environment. The image pins Swift 6.4.3 on Ubuntu 26.04 LTS.
- **Linux contract rollout.** `scripts/test-linux-core.sh --bridge --ported` runs the registered CLI cases that use the SwiftPM build. The Docker runner drops to an ordinary user for the bridge suite and preserves the container's file-descriptor limit so the daemon can exercise every isolated store. `scripts/test-linux-installed.sh <artifact-directory>` runs the installed package contracts. Each of these drives the installed CLI and GTK window and counts toward both suites. The contract checker reports those counts, requires Linux coverage for new or changed expectations with `--linux-base`, and rejects remaining gaps with `--require-linux`.
- **Visible Linux tests.** `scripts/test-linux-core.sh --ui /tmp/playhouse-linux-ui` runs every registered Linux UI case against the native GTK app. Use `--case <id>` to focus a case. An ordinary user runs the app and drives its controls through AT-SPI and Xvfb input in an isolated session. The tests use real Git fixtures, the daemon, and isolated app data. The output directory holds the window captures and app logs.

## Porting and verification workflow

1. Pick an existing named contract. Trace its macOS UI and CLI paths to the shared manager, persistence, and provider boundary. Use that manager on Linux and preserve the same user actions, results, and persisted state.
2. Port the missing atoms and platform shims, then build the shared composite. Keep access to native widgets in PlayhouseUI or the native-view factory. Use the Mac Catalog to capture fixtures and compare Linux candidates with `scripts/test-linux-core.sh --atoms /tmp/playhouse-linux-atoms`. Select exact comparison for identical rendering. Record measured, fixture-specific limits or a reason for advisory results when the native renderers differ.
3. Run the CLI case in Docker against the real daemon. Drive the visible GTK case through accessibility and input in the Docker graphical session, with the same named expectation and an isolated GRDB store. Register each Linux case only after it passes; a case written but not passing yet stays in the `pending` list of `LinuxPortCases.json`. `docs/linux-ui-porting.md` describes the case-by-case porting loop. Inspect affected Mac behavior in the existing macOS test workflows.
4. Run `scripts/test-linux-release.sh /tmp/playhouse-linux-release` before a Linux release. It requires the full shared contract, runs all CLI and UI cases in Docker, and writes UI, installed package, and atom comparison artifacts. Verify the installed arm64 Debian package in an Ubuntu Desktop Wayland guest under VMware Fusion on the Mac. Exercise desktop launch, daemon reconnect and persistence on restart, and signed in-app update staging, restart, and rollback from the installed package.

### Package and installed smoke test

Build the Debian package in native arm64 Docker. Use a dedicated Ubuntu Desktop 26.04 arm64 guest in VMware Fusion with an active Wayland session, SSH key access, and a test user that can install local packages. Seed the SSH host key for that guest before running the smoke test.

```sh
scripts/package-linux.sh 0.1.0 /tmp/playhouse-packages
scripts/test-linux-fusion.sh /path/to/ubuntu.vmx playhouse /path/to/guest-ssh-key \
  /tmp/playhouse-packages/playhouse_0.1.0_arm64.deb
```

Set `PLAYHOUSE_FUSION_GUEST_IP` to the guest's IPv4 address if Fusion cannot report it. Set `PLAYHOUSE_FUSION_KNOWN_HOSTS` for a separate guest host-key file. The smoke test reinstalls the supplied package, verifies its version and executable paths, and checks for the real Playhouse window in the guest's Wayland session. It closes the window, creates a schedule through the installed CLI, observes a successful user-level systemd timer run, and confirms that clearing the last schedule disables the timer.

### Signed package updates

Development packages leave automatic updates off. For a stable package, set `PLAYHOUSE_LINUX_RELEASE_CHANNEL=stable` and pass the build and commit as `PLAYHOUSE_LINUX_BUILD_NUMBER` and `PLAYHOUSE_LINUX_RELEASE_COMMIT` when building. Generate the Linux payload with `scripts/linux/release-manifest.py` and sign that payload with `scripts/release-tool.sh sign`. Attach the signed `playhouse-linux-release.json` and versioned `.deb` to the corresponding GitHub release. Keep those assets for installed versions available so the updater can stage a verified rollback package.

The daemon keeps the release state and waits for active conversation turns, plugin agents, and unsent drafts. The GTK app starts administrator authorization from its desktop session once these finish. The privileged installer independently verifies both archive signatures and exact package metadata before calling APT. A failed startup restores the prior signed package and reopens Playhouse in the same data directory.

```sh
scripts/build-linux-update-fixtures.sh /tmp/playhouse-update-fixtures
scripts/test-linux-update-docker.sh /tmp/playhouse-update-fixtures /tmp/playhouse-update-docker-results
scripts/test-linux-fusion-updates.sh /path/to/ubuntu.vmx playhouse /path/to/guest-ssh-key \
  /tmp/playhouse-update-fixtures /tmp/playhouse-packages/playhouse_0.1.0_arm64.deb \
  /tmp/playhouse-update-results
```

The Docker test runs the installed packages in a disposable desktop session and captures the visible update states. Run the Fusion test with Playhouse closed and the restore package's version installed. Both use a fixture signing key and localhost HTTPS feed. They check an incompatible offer and the release-list fallback, cancel a real download, and hold installation on an unsent draft. They also check that a desktop that fails to quit leaves the original package intact and that the daemon rejects new work during the install handoff. A successful update reopens the existing task with the new CLI and daemon. A signed fixture whose desktop cannot launch exercises rollback. The Fusion runner restores the package that was installed before the test and collects the update logs.

## Interfaces a port implements

### Storage: GRDB instead of SwiftData

`Core/Storage/ModelStore.swift` is a small model store over GRDB (SQLite):

- `PersistentModel` classes (`BoardTask`, `StandaloneChat`) declare their columns in a property table.
- `PlayhouseModelContainer` owns the database pool.
- `@Observable PlayhouseModelContext` keeps an identity map. A save writes only the changed columns, in one transaction. Each save bumps a store-wide revision and records tombstones for deleted rows.
- `ModelFetch` / `ModelFilter` express queries, and `ModelQuery` lets a view observe a query result.

The app and the bridge daemon share `Playhouse-v3.sqlite`. On macOS `StoreChangeSignal` posts a Darwin notification. On Linux it watches the store directory for database, WAL, and post-commit marker changes using inotify. In both cases, the receiver reconciles against the committed store revision.

**No SwiftData import.** Playhouse no longer reads the SwiftData stores of earlier releases (`Playhouse-v2.store`, `Playhouse.store`). A data directory with no `Playhouse-v3.sqlite` starts with an empty store, and any SwiftData files beside it are never read, changed or deleted. The bridge case `test_legacy_swiftdata_store_is_left_untouched` covers this.

### PlatformServices

`Core/Platform/PlatformServices.swift` is the single protocol for operating-system services. It covers:

- the clipboard;
- opening files and URLs, and revealing files in the file browser;
- application lookup and the system sound;
- cursors;
- the key window and screen frames, and mouse-button state;
- alerts and confirmations, and activating or terminating the app;
- file choosers and attachment images;
- the scheduler login item (`SMAppService`) and its settings.

`Platform.services` holds the implementation. The macOS app and daemon install `MacPlatformServices` at launch. On Linux, `LinuxPlatformServices` sends Review and Waiting Response alerts to the desktop sound service through libcanberra. The Docker bridge runner starts a private PulseAudio sink so the production audio path also works in the headless suite. The installed desktop enables its systemd user timer while an active schedule exists. The timer invokes the packaged CLI every minute in the user's session, including when the window is closed. Services still pending use the defaults in `UnavailablePlatformServices`.

### POSIX

`Core/Platform/POSIX.swift` is the only place that imports `Darwin` or `Glibc`. It provides:

- C-function forwarders, file locks, atomic file swaps, extended attributes and sockets;
- process spawn and introspection, and `ProcessExitWatch` / `FileWriteWatch`.

On Linux, process introspection reads `/proc`, process exit uses pidfds, and file writes use inotify. `Core/Platform/Hashing.swift` uses CryptoKit when it exists and a portable SHA-256/SHA-1 otherwise.

### Native views

`Atoms/NativeViews.swift` declares `NativeViewFactory`. Atoms and composites reach AppKit-backed views only through it, using stand-in views (`PHNative…`):

- the chat composer's text editor and the effort slider;
- selectable and annotated transcript text, and code-block text;
- the skill/rule text editor;
- the terminal session and panel (`NativeTerminalSession`);
- the Monaco diff editor;
- the settings section the app adds.

The app installs `MacNativeViews` (`App/NativeViews/MacNativeViews.swift`), which wraps the existing `NSTextView`, SwiftTerm and WKWebView implementations. The Linux app installs `LinuxNativeViews` (`LinuxNativeViews/LinuxNativeViews.swift`); its task terminal (`LinuxNativeViews/LinuxTerminalPanel.swift`) runs each shell in a VTE terminal (`libvte-2.91-gtk4`, through `Platform/LinuxVte`), with the same panel, panes and Clear Dark/Clear Light colors as the macOS SwiftTerm panel.

### ScriptEngine

`Core/Plugins/Runtime/ScriptEngine.swift` is the protocol `PluginRuntime` uses to run plugin scripts. It can evaluate a script, set globals, call a global function, and define native objects that call back into Swift. macOS uses Apple's JavaScriptCore framework. Linux uses JavaScriptCoreGTK through its C API.

### PlayhouseUI on SwiftCrossUI

`Playhouse/UI/Linux` gives the composites the SwiftUI surface they use, on top of SwiftCrossUI and GTK4, so the same composite source compiles on both platforms:

- `PH…` names for SwiftCrossUI's views and modifiers, and the SwiftUI members SwiftCrossUI lacks (`GTKCompat.swift`, `GTKSwiftUICompat.swift`): view modifiers that read their own state and environment, `@Observable` objects in the environment, `@AppStorage`, accessibility identifiers, labels and values set on the GTK widget, and `.id()`.
- Layout (`GTKLayout.swift`): `PHLayout` over SwiftCrossUI's layout, geometry readers, preferences, and offsets drawn by a C widget that neither takes space nor takes clicks.
- Presentation (`GTKPresentation.swift`, `GTKPopover.swift`): alerts and confirmation dialogs as sheets, popovers on a GTK popover, timeline views, and scroll views whose wheel scrolls and adjustments reach `PHScrollSurface`.
- Drag and drop (`GTKDragDrop.swift`) through GTK drag sources and drop targets.

GTK owns the main loop, so a Foundation `Timer` never fires in the app; repeating work runs as a main-actor task. Linux Foundation also keeps each process's copy of the preferences in memory and never reloads another process's writes, which cfprefsd shares on macOS. The daemon posts `WorkspaceSettings.changeSignal` after any request that changes a preference, the app reloads its copy on that signal (`WorkspaceSettings.followPreferenceWrites`), and `@AppStorage` writes go to disk at once.

### Icons

`UI/Neutral/PHIcon.swift` names every icon the atoms and composites use as an enum case. `named(_:)` covers plugin-supplied names. Each case has `sfSymbolName` for macOS and `iconThemeName`, a freedesktop icon-theme name a GTK backend can use. Plugins keep passing icon names as strings, and the names are still SF Symbol names.

## Where the boundaries are weaker than they look

- **Many PlayhouseUI call sites rely on SwiftUI members.** Accessibility modifiers, `PHLayout`, preference keys and anchors, `PHTimelineView`, `PHScrollViewReader`, focus state, `.onKeyPress`, drop delegates, `.matchedGeometryEffect`, `.popover` and `.sheet` need compatible SwiftCrossUI members or shims. AppKit members reached through `PHPlatformColor` and `PHPlatformFont` need the same treatment.
- **`WorkspaceTheme`, the shared palette, sits in a macOS shim file** (`UI/SwiftUI/MacInteractionShims.swift`). Its color values are neutral; only the adaptive-color bridging is platform-specific.
- **`PlatformServices` is one protocol, as the task asked, but it mixes two layers.** The clipboard, opening files and URLs, sounds and the login item are system services that Core and the daemon use. Cursors, window and screen frames, mouse-button state, synchronous alerts (`confirmAlert -> Bool`) and file choosers are UI services, which only Views uses. GTK4 on Wayland has no blocking dialogs and no global window, screen or mouse state, so a port should split the protocol (system services in Core, window services in PlayhouseUI) and make confirmation asynchronous. The daemon installs `MacPlatformServices` but never calls its window members.
- **The model store knows its two models** (`ModelStoreSchema.tables`). Tombstones in `deleted_models` are never pruned, and a context's identity map keeps every row it has fetched. None of this affects correctness.
- **`NativeViewFactory.settingsSection()`** injects an app composite (the updater's settings), not a native control. `MacNativeViews.terminalPanel` expects the session type it made itself.

## What a Linux port still has to do

- Fill the gaps left in the SwiftCrossUI-backed PlayhouseUI surface: `PHScrollViewProxy.scrollTo` does nothing yet, shadows, transitions and z-ordering are ignored, and the GTK app's chrome (the window's app bar) still differs from the macOS toolbar.
- Make SwiftCrossUI's layout invalidation finer. Views can't be compared, so the fork re-lays out every view below one whose body re-ran. A streamed reply re-runs the task conversation's body for each change and re-lays out the whole transcript, and the window can stall for seconds during a long turn. SwiftUI skips unchanged subtrees by comparing views.
- Finish the Linux platform services for clipboard, file and URL opening, file choosers, alerts, cursors, and window frames.
- Finish the Linux `NativeViewFactory` (`LinuxNativeViews/LinuxNativeViews.swift`): the composer, transcript text and editors use GTK text views today; the terminal is a placeholder until a VTE terminal replaces it, and the diff shows plain side-by-side text until a WebKitGTK diff view replaces it.
- Logging through something other than OSLog (it falls back to standard error).
- Tighten the atom snapshot fixtures. Every atom has advisory fixtures with macOS references (`scripts/atom-snapshots/README.md`); as an atom matches on GTK, move its fixtures to `exact` or a measured `tolerance`.
- Port the remaining named CLI and UI cases. The shared checker reports the registration count and refuses release while cases are missing. Add each installed update workflow to the same registry once its CLI and visible assertions pass.
- Verify scheduled task editing, the Scheduled Tasks page, and recurring templates through visible Linux cases. They are the shared composites, as is the composer's schedule hint. The CLI exercises the shared scheduler, and the Linux package supplies its user-session timer, which the daemon rechecks after every schedule change and after deleting or archiving a task.
- Send plugin surfaces the app-activation event and section-content preference on Linux; `PluginSurfaceView` does not yet emit them there.
