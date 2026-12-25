# Playhouse Electron

Run commands in this directory with Node 22.15+ and pnpm 10.28.2.
Point `PLAYHOUSE_BIN` at a directory containing matching `playhouse-cli`
and `playhouse-daemon` executables. On macOS use the native Debug
app's Contents/MacOS. On Linux use a Debug build with its
`playhouse-identity.json` alongside the executables.

```sh
pnpm install --frozen-lockfile
pnpm check
pnpm start
pnpm test
```

File → New Window opens another view of the same board. New Task opens
the new pending task's conversation, and an existing card opens its
task's. The conversation shows the saved prompt in its composer; Back saves
the draft. Conversation execution and repository choice belong to later
ports.

## Window chrome and navigation

`src/main/window.ts` gives board windows the native main window's chrome: titled by
`PLAYHOUSE_WINDOW_TITLE`, else `Playhouse — <PLAYHOUSE_WORKTREE_LABEL>`, else Playhouse, 1280 × 820
by default and at least 980 × 640, with no system title bar. The renderer draws the 32-point
title bar (`shell/TitleBar.svelte`). On macOS it sits under the traffic lights, and the menu bar
carries Settings… (Cmd-,), Plugins and Debug. On Linux the window has no window-manager frame,
and the bar holds the title, Debug, Plugins, Settings (Ctrl-,) and the Minimize and Close buttons.
The first window reopens at the frame it closed with (`windowFrame` in `electron-preferences.json`)
when that frame still lands on a display. Command-N is New Task, as natively, so File → New Window
has no shortcut.

`shell/navigation.svelte.ts` holds what a window shows; there is no router or URL. The board
(`shell/Board.svelte`: header, 216-point sidebar, columns, standalone chat overlay, Done archive)
stays mounted and live. A task conversation (`shell/TaskView.svelte`) or the Settings page covers
it. While covered, the board is inert, hidden from assistive technology, and its shortcuts are
off. Back (Cmd-[) shows it again with its scroll positions, the open chat and focus on the control
that opened the task. New Task creates the pending Untitled task through the shared manager
(`task new`). Back saves the composer's draft as the task's unsent prompt, discards a new task
nobody added work to (`task delete --if-empty`), and returns.

`shell/shortcuts.ts` mirrors `AppShortcut`. Every shell button with a shortcut names it in its
hover hint, as `AtomShortcut.help` does ("Create a new task (⌘N)", "(Ctrl+N)" on Linux). The
conversation, composer, Skills page, Settings and standalone chat show only their frames here;
their ports fill them in. The Plugin Catalog stays a window on both platforms; the Linux
app's catalog page over the board is left to the plugins port.

## Board and task lifecycle

`shell/board/model.ts` builds each column and card as an atom tree, the way the native
KanbanBoardView and TaskItemView compose atoms: the column order and stacking (Blocked over
Backlog, Waiting Response over In Progress, then Review), the Waiting Response tint, each card's
title, live progress row, status message, working or idle time, the Send arrow for a Backlog task
it can start, its epic and label tags, its clock badge, and its context menu (Move to Done, Move to
Review, Add to Epic, Labels, Rename, Delete). The board
refetches tasks on the daemon's events, so a status, progress or title change from the CLI or an
agent shows at once, and a restart reads the same store. A card drags (HTML5, carrying its task
ID) onto a column or the Done drawer at the right edge, which opens while a Waiting Response,
Blocked or Review card is held. Moves, renames (`shell/board/RenameSheet.svelte`), starts and
deletes go through the same bridge operations as the CLI (`task move`, `task rename`,
`task start`, `task delete`); their failures and the unmerged pull request and discard-changes
confirmations raise the native alerts (`shell/Alert.svelte`). Command-F opens the board search,
and `shell/DoneArchive.svelte` pages and searches Done tasks 40 at a time.

## Epics, labels, dependencies and scheduling

`shell/board/organize.ts` builds the Backlog's epics (EpicItemView: the card in its color, the
header that opens and closes it, the waiting, in progress and done counts and their task lists,
the green check, Rename Epic and Delete Epic in its right-click menu), the card tags, Add to Epic
and the Labels sheet as atom trees; `shell/board/EpicItem.svelte` puts the waiting tasks' cards in
the open epic and `shell/board/TreeSheet.svelte` presents the sheets. Every change goes through
the daemon's `epic`, `label`, `task dependency` and `schedule` operations, the CLI's, through one
validated `organize` IPC call (`organizeRequest` in `src/main/bridge.ts`).

The task header shows the status and, beside it, the Dependencies button
(`shell/DependencyLinks.svelte`): a popover of status-colored links that open their tasks, and
Add dependencies, whose choices the daemon lists (`task dependency choices`) and which reports a
refused save, such as a cycle, in the sheet. A Blocked task's status message sits below them.

The composer's schedule button and Send (`shell/ComposerSchedule.svelte`, with
`shell/board/schedule.ts` for the hint's state and wording) arm a one-time or recurring schedule,
which Send saves with the draft (`schedule set`); Done saves a moved time on a task already
scheduled, and Remove clears it. The sidebar's Scheduled Tasks button opens
`shell/board/ScheduledTasks.svelte`, the plugin's popover: its rows open, pause and resume, run
now, open the last run and delete (after the plugin's confirmation inside the popover), and New
Task opens a task with the hint on Recurring. Sending a message from the composer belongs to the
conversation port, so Send stays disabled until a schedule is armed.

## Repositories, worktrees and pull requests

`shell/repositories/model.ts` builds the task header's repository chips (RepositoryChipsView: a
chip per repository with its active worktree's badge, the remove button, the `+N` overflow
popover past three chips, the linked pull request numbers and the Add repository button,
Command-Shift-R), the Add repository picker (recent repositories, the default parent folder's
suggestions, search, keyboard navigation, Replace and Add) and the worktree settings popover
(the worktree menu, branch, Branch From and merge target fields, Remove worktree and Add
worktree) as atom trees; `shell/repositories/RepositoryChips.svelte` holds their state. Every
change goes through the daemon's `task repository` operations, the CLI's, through one validated
`workspace` IPC call (`workspaceRequest` in `src/main/bridge.ts`). The picker adds a repository
with `task repository select`, the shared `WorkspaceManager.selectRepositories` the native picker
also calls: it stays pending without touching Git until the next turn, and the selection is
remembered for the next New Task, which restores it (only folders that are still Git
repositories) when it opens. The native workspace roots editor sheet is never presented, so roots
stay a CLI operation (`task roots set`).

The board card's pull request row (`shell/board/pullRequests.ts` and
`pullRequestState.svelte.ts`) shows the pull request mode pill (Manual, PR, Green, Merge; on a
Backlog card it sits on the time row while the pointer is over the card), Create PR, the
probed pull request links colored by health (`task pr status --shared`, when the card appears,
when its links change, on window focus with a three second cooldown and every three minutes
while a check is pending) and Complete for merged pull requests. The daemon's
`PullRequestModeService` acts on the chosen mode; the app sends it `app.launched` and
`app.focus` (`plugin.event`). The header and the Done archive show the task's linked pull
requests, including links by URL without a worktree.

## Design system and atoms

`src/renderer/design` holds the shared look: `tokens.css` (semantic colors with `light-dark()`
pairs taken from the native appearance, text styles, spacing, radii, the focus ring and motion
durations), `theme.ts` (System, Light and Dark set `data-theme` and `color-scheme`; the saved
appearance comes from the settings manager), `fonts.css` and `typography.ts` (SF on macOS; Inter
and JetBrains Mono with the native tracking on Linux), `icons.ts` and `PHIcon.svelte` (a
`PHIcon` name is an SF Symbol: macOS draws the system symbol through the main process, Linux
the bundled `Playhouse/Resources/LinuxIcons` glyph at the native frame), `motion.ts` (every
animation honors Reduce Motion) and `selection.ts` (Select All scoped like AppKit).

`src/renderer/atoms` draws every plugin atom (`Atom<Type>.svelte`, found by `registry.ts`) from
the tree the daemon's plugin runtime renders; overlays and controls build on Bits UI. Plugins ▸
Plugin Catalog opens the atom pages (the native catalog's JavaScript pages, rendered by
`plugin render`), and Debug ▸ Highlight Native Atoms outlines each atom as a container (orange)
or a leaf (green), persisted in the profile's `electron-preferences.json`.

`capture-atoms.mjs <output>` captures every fixture of `scripts/atom-snapshots/catalog-fixtures.json`
on the native snapshot canvas (`#snapshot`); the runners call it with `--atoms`
(`scripts/test-ui-tart.sh --electron --atoms`, `scripts/test-linux-remote.sh electron <output> --atoms`)
and `parity/compare.py` compares the captures with the macOS references.

## Isolation

Development creates a DEBUG test identity per profile. It uses a
checkout-specific temporary folder by default. Set
`PLAYHOUSE_ELECTRON_PROFILE` to a private directory under the system
temporary directory for another development profile. Swift enforces the
temporary-directory restriction. Profiles include Chromium state, a
separate Swift store, preferences, managed worktrees and a socket derived
from the bridge service name.

For packaging, point `PLAYHOUSE_BIN` at production binaries and run
`pnpm pack` for an unpacked build or
`pnpm build && pnpm exec electron-builder --config electron-builder.cjs`
for the configured platform target. Distribution signing is external.
The packaged app ignores the development overrides. macOS uses the Swift
worktree identity `we1ec700000000001` under Playhouse/Worktrees. Linux
sets XDG_DATA_HOME to the app's dedicated Playhouse Electron folder.

## Recovery and verification

Main uses CLI status for Swift's startup lock and binary replacement
checks. Requests use v1 length-prefixed JSON, one connection per request.
A dropped subscription triggers another startup check and subscription
with bounded backoff. The event stream has no replay cursor. Each window
invalidates its TanStack Query snapshot on events and reconnect, with
15-second refresh for missed events. Writes are never automatically replayed.

`pnpm test` runs the wire tests and the Playwright parity suite
(`pnpm test:ui`, `tests/*.spec.ts`). Each Playwright test is named with
its shared contract case ID and opens its own isolated profile with a
real store and daemon; select cases with `pnpm test:ui --grep <case-id>`.
The Electron portion of
`test_worktree_app_profiles_isolate_identity_and_store` runs two
concurrent temporary profiles and checks sandbox settings, independent
navigation, draft persistence, CLI changes, daemon replacement and
diagnostics. The original CLI case covers the native launcher and
primary/linked checkout rules. The native suites remain the reference;
`parity/README.md` describes the parity matrix, the shared screen
fixtures and the pixel comparison with the native references.

Run the suite in Tart on macOS and on the shared Linux runner with
fresh output directories:

```sh
PLAYHOUSE_UI_SCREEN_WIDTH=1920 PLAYHOUSE_UI_SCREEN_HEIGHT=1200 \
  scripts/test-ui-tart.sh --electron [--case ID]
scripts/test-linux-remote.sh electron /tmp/electron-results [--case ID]
```

The Linux runner downloads, installs and builds nothing for these runs. On the Mac,
`scripts/linux/electron-bundle.sh` runs `pnpm check` and `pnpm build` and sends the built `out/`
with every run. It also prepares a dependencies archive (`node_modules` plus the
checksum-verified Electron Linux x64 runtime), cached in `~/Library/Caches/Playhouse/electron-linux`
by lockfile and installed in a staging directory from the lockfile alone. The runner keeps
that archive by content digest, so it is uploaded only when the lockfile changes. The app
archive is byte-stable, so an unchanged rerun transfers nothing for either archive.
Node, the libraries Electron loads, and PulseAudio (so status sounds are recorded as played
at volume 0) come from the runner image.
