# Playhouse

Run `scripts/run.sh` with Node 22.15+, pnpm 10.28.2, Swift 6 and Python 3. On macOS install Xcode and select its command line tools. Each worktree has an isolated profile. Use `scripts/playhouse.sh help` for automation.

The [app package](app/) contains the main process, preload API, Svelte renderer and Playwright tests. Playhouse/Core provides the persistent board and shared operations for the CLI and daemon. Playhouse/Resources contains the plugin runtime, fonts and icons.

## Verification

- `pnpm --dir app install --frozen-lockfile` then `pnpm --dir app check` and `pnpm --dir app test:wire`
- `scripts/check-test-parity.py` checks the contract against both suites.
- `swift test --package-path Playhouse --filter ModelStoreTests` checks the schema and migrations on every push and pull request. When adding a persisted property, bump `ModelStoreSchema.version` and update the recorded columns in `ModelStoreTests`.
- `scripts/test-e2e.sh [--case ID]` runs headless checks.
- `scripts/test-ui-tart.sh [--case ID]` runs Playwright in the shared macOS VM. Use `--atoms` for snapshots.
- `scripts/test-full-e2e.sh` runs both suites.

## Distribution

Use `scripts/release.sh VERSION --dry-run` to prepare and verify a signed archive without publishing. Run `scripts/package-linux.sh VERSION OUTPUT_DIRECTORY` for the arm64 Debian package.

Every macOS release with a published predecessor checks the board upgrade, including dry runs and runs with `--skip-tests`. The previous release creates a task in a disposable profile. The candidate must list that task, preserve its draft, save an edit and read it after a daemon restart. A failed download, verification or upgrade stops publication. This checks database compatibility across the native and Electron builds while keeping their installed profiles separate.
