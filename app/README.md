# Playhouse app

Start from the repository root with `scripts/run.sh`. For an isolated development profile set `PLAYHOUSE_BIN` to the directory containing the built CLI and daemon and run `pnpm start` here. Use `pnpm run pack` for an unpacked distribution.

The main process owns windows and bridge connections. Preload exposes typed operations to the Svelte renderer. Tests use temporary profiles and the same tools as the app. See the [project guide](../README.md) for verification.
