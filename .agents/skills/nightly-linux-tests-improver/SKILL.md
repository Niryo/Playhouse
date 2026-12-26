---
name: nightly-linux-tests-improver
description: PAUSED (Linux testing is paused until the user resumes it; do not use otherwise). Improve Playhouse's Linux GTK UI and headless bridge tests on the remote desktop during a nightly round. Diagnose failures and flakiness, measure speedups, verify registered coverage, and report results.
---

# Linux nightly tests improver

> **Paused.** Linux testing is paused while the app is migrated to Electron on macOS (see "Linux tests are paused" in `AGENTS.md`). Do not run anything in this skill unless the user explicitly asks to run Linux tests again in the current conversation; then set `PLAYHOUSE_ALLOW_LINUX_TESTS=1` for `scripts/test-linux-remote.sh`, which refuses to run without it.

An explicit invocation runs one Linux improvement round. Read `AGENTS.md` and
[the Linux UI guide](../../../docs/linux-ui-porting.md) for the remote development
loop, test APIs, artifact locations, and verification rules. Keep repairs scoped to
Linux test or product behavior. If a fix would require cross-platform product
changes, record the evidence and leave that fix for a separate task.

## Baseline and diagnosis

1. Record the starting HEAD, staged and unstaged paths, and `scripts/test-linux-remote.sh status` availability.
   Save logs and artifacts in a new round directory under
   `/tmp/playhouse-nightly-linux-tests/`. Read the latest round's report, compare
   its recorded HEAD with the current branch, and start with any carried failures.
   Preserve existing work in the checkout.
2. Read `Playhouse/BridgeTests/LinuxPortCases.json`. The `ui`, `cli`, and
   `installed` lists define the registered coverage for each runner. Record the
   pending coverage separately. If a carried case still exists, reproduce it with
   `scripts/test-linux-remote.sh ui <new-dir> --case <id> ...` for GTK or
   `scripts/test-linux-remote.sh bridge --case <id>` for the bridge.
   Include the preceding cases when the failure depends on order. A retry that
   passes leaves the cause open.
3. Run the full registered GTK suite with `scripts/test-linux-remote.sh ui <new-dir> --all`
   and the registered bridge suite with `scripts/test-linux-remote.sh bridge --ported`.
   Collect exit codes, per-case results and wall times. Run suites sequentially so
   they do not compete for desktop resources. If needed, split the GTK run into
   explicit batches from the `ui` list and check that every ID runs once. Preserve
   build/cache state, optimization level, and job count when comparing timings.
   Use `scripts/test-linux-remote.sh core` for core changes and
   `scripts/test-linux-remote.sh installed <artifact-dir>` for registered package or
   updater cases (currently blocked by ARM64 requirements, never fall back locally).
4. Start triage with the failed case's log. Copy its returned artifacts, including
   `failure-window.png` and `app.log`, before another run replaces them. Read the
   accessibility subtree from a failed wait and correlate it with the app and
   bridge logs. Measure
   cold build time separately from execution time.

## Repair and confirmation

- Fix proven causes and keep the contract assertions, real persistence, and
  isolated fixtures intact. Wait for observable state when a case races the app.
  Use fixture providers and remove diagnostic tracing before confirmation.
- Batch focused GTK reruns through `scripts/test-linux-remote.sh ui <new-dir> --case <id> ...`.
  Confirm repairs with the one-shot runner
  `scripts/test-linux-remote.sh ui <artifact-dir> --case <id>` for each affected
  case. Repeat relevant bridge cases explicitly with `bridge --case <id>`.
- Follow the applicable review and verification gates in `AGENTS.md`. Check the
  test contract with `python3 scripts/check-test-parity.py` when changing test
  cases or registrations. Confirm every registered GTK and bridge case ran
  exactly once in their respective final runs, with zero failures, skips, or
  incomplete results. Reuse a green baseline when its inputs are unchanged.
  Compare suite and affected-case timings with the baseline before claiming a
  speedup.

## Report and publish

Write a `report.md` in the round directory with starting and final HEADs, suite
case counts and timings, the evidence and fix for each failure or flake, artifact
paths, open issues to carry into the next round, and any change in coverage.
When the final runs and applicable gates are green, stage only this round's
changes, commit, and push to the branch's configured upstream under the scoped
authorization in `AGENTS.md`. If any gates remain open, record the blocker and
leave the changes uncommitted. Keep returned artifacts in the round directory.
The remote worker cleans up automatically. Verify with `scripts/test-linux-remote.sh status`.
