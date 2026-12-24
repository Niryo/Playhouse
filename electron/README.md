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

`pnpm test` runs the Electron portion of
`test_worktree_app_profiles_isolate_identity_and_store` on two concurrent
temporary profiles. It checks sandbox settings, independent selection,
draft persistence, CLI changes, daemon replacement and diagnostics.
Alpha.png and Beta.png capture the boards after recovery. The original
CLI case covers the native launcher and primary/linked checkout rules.
The native suites remain available for reference, including the GTK
D-Bus registration and repository picker checks.

From the checkout root run
`scripts/test-linux-remote.sh electron /tmp/electron-results` with a fresh
output directory to use the shared Linux runner and Xvfb.
