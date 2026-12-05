---
name: nightly-linux-tests-improver
description: Improve Playhouse's Linux GTK UI and headless bridge tests in Docker during a nightly round. Diagnose failures and flakiness, measure speedups, verify registered coverage, and report results.
---

# Linux nightly tests improver

An explicit invocation runs one Linux improvement round. Read `AGENTS.md` and
[the Linux UI guide](../../../docs/linux-ui-porting.md) for the Docker development
loop, test APIs, artifact locations, and verification rules. Keep repairs scoped to
Linux test or product behavior. If a fix would require cross-platform product
changes, record the evidence and leave that fix for a separate task.

## Baseline and diagnosis

1. Record the starting HEAD, staged and unstaged paths, and `docker info` availability.
   Save logs and artifacts in a new round directory under
   `/tmp/playhouse-nightly-linux-tests/`. Read the latest round's report, compare
   its recorded HEAD with the current branch, and start with any carried failures.
   Preserve existing work in the checkout.
2. Read `Playhouse/BridgeTests/LinuxPortCases.json`. The `ui`, `cli`, and
   `installed` lists define the registered coverage for each runner. Record the
   pending coverage separately. If a carried case still exists, reproduce it with
   `scripts/linux/dev/run-cases.sh <id>...` for GTK or
   `scripts/test-linux-core.sh --bridge --case <id>` for the bridge.
   Include the preceding cases when the failure depends on order. A retry that
   passes leaves the cause open.
3. Run the full registered GTK suite with `scripts/linux/dev/run-cases.sh -r -a`
   and the registered bridge suite with `scripts/test-linux-core.sh --bridge --ported`.
   Collect exit codes, per-case results and wall times. Run suites sequentially so
   they do not compete for Docker resources. If needed, split the GTK run into
   explicit batches from the `ui` list and check that every ID runs once. Preserve
   build/cache state, optimization level, and job count when comparing timings.
   Use `scripts/test-linux-core.sh` for core changes and
   `scripts/test-linux-installed.sh <artifact-dir>` for registered package or
   updater cases when the round touches those paths.
4. Start triage with the failed case's log. Copy its Docker artifacts, including
   `failure-window.png` and `app.log`, before another run replaces them. Read the
   accessibility subtree from a failed wait and correlate it with the app and
   bridge logs. For a slow case, use `PLAYHOUSE_LINUX_UI_PROFILE=1` with the dev
   runner to distinguish command time, accessibility reads, and waits. Measure
   cold build time separately from execution time.

## Repair and confirmation

- Fix proven causes and keep the contract assertions, real persistence, and
  isolated fixtures intact. Wait for observable state when a case races the app.
  Use fixture providers and remove diagnostic tracing before confirmation.
- Batch focused GTK reruns through `scripts/linux/dev/run-cases.sh <id>...`.
  Confirm repairs with the one-shot runner
  `scripts/test-linux-core.sh --ui <artifact-dir> --case <id>` for each affected
  case. Repeat relevant bridge cases explicitly with `--bridge --case <id>`.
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
leave the changes uncommitted. Copy the evidence you need before running
`scripts/linux/dev/down.sh` to remove the worktree's dev container and volume.
