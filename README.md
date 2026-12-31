# Playhouse

Run `scripts/run.sh` with Node 22.15+, pnpm 10.28.2, Swift 6 and Python 3. On macOS install Xcode and select its command line tools. Each worktree has an isolated profile. Use `scripts/playhouse.sh help` for automation.

The [app package](app/) contains the main process, preload API, Svelte renderer and Playwright tests. The [Electron worker](app/src/main/core/) owns SQLite stores and shared operations for the app and [CLI](app/src/main/cli/). See [the bridge guide](docs/bridge.md) for lifecycle and update details. Playhouse/Resources contains the plugin runtime, fonts and icons.

## Verification

- `pnpm --dir app install --frozen-lockfile` then `pnpm --dir app check` and `pnpm --dir app test:wire`
- `scripts/check-test-parity.py` checks the contract against both suites.
- `pnpm --dir app test:core` checks the worker, renderer policies and SQLite migrations. For persisted fields, update `app/src/main/core/schema.json`, increment the version in `store.cjs`, and test the upgrade in `policy.test.cjs`. CI also checks the historical Swift schema for compatibility.
- `scripts/test-e2e.sh [--case ID]` runs headless checks.
- `scripts/test-ui-tart.sh [--case ID]` runs Playwright in the shared macOS VM. Use `--atoms` for snapshots.
- `scripts/test-full-e2e.sh` runs both suites.

## Distribution

### macOS on Apple Silicon

Use the primary checkout on clean, synchronized master with the tools listed above and GitHub CLI signed in. Use the original Playhouse Release Signing certificate and Playhouse Release Manifest Key in the login keychain. Restore missing credentials from backup. Generating replacements with `scripts/release-setup.sh` would break trust with installed versions.

1. Run `scripts/release.sh --bump minor --dry-run --notes-file /absolute/path/to/notes.md`. Choose the bump appropriate to the release. This runs the bridge suite, builds the optimized Swift CLI and daemon and bundles them with Electron and the plugin runtime. The standalone app needs no checkout, Node installation or Swift toolchain.
2. Inspect `/tmp/playhouse-release/<version>/Playhouse.app`, `Playhouse-<version>.zip` and the signed `playhouse-release.json`. Rehearse initial launch and an update on an isolated Mac with a disposable board. Check the task list, drafts, settings and a second launch. The release uses a self-signed certificate and lacks Apple notarization. Browser downloads may be blocked by Gatekeeper. For a fresh install of a published build use `scripts/install-release.sh`.
3. When approved for publication, repeat the release command without `--dry-run`. It rebuilds, tags, publishes and checks the latest feed.

Native v0.9.0 and stable Electron use the same update button, feed filename, bundle ID (`com.playhouse.app`), bridge service and board under `~/Library/Application Support/Playhouse`. Restarting into the update replaces Playhouse.app in place. No data copy or separate installation is needed. Unpublished Electron preview profiles remain separate.

Every release with a predecessor verifies the previous signed archive, checks the packaged profile and asks the previous CLI to accept the signed candidate. In a disposable profile the previous release creates a task. The candidate must preserve its draft, save an edit and read it after an app restart. These gates also run with `--skip-tests`. They do not exercise the published GitHub feed or a live GUI swap before publication.

### Linux

Run `scripts/package-linux.sh VERSION OUTPUT_DIRECTORY` for the arm64 Debian package.
