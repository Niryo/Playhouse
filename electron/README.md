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

File → New Window (Cmd/Ctrl+N) opens another view of the same board.
The shell displays tasks and saves new standalone Backlog drafts.
Opening an existing card shows its saved prompt read-only. Conversation
execution, repository choice and the rest of the native board are outside
this shell.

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
selection, draft persistence, CLI changes, daemon replacement and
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
