---
name: nightly-test-improver
description: Run Playhouse’s full macOS Tart UI suite, repair failures and flakes, and reduce measured runtime while preserving coverage. Use for explicit nightly test improvement runs or full UI suite maintenance. For routine feature verification use focused cases.
---

# Nightly Test Improver

Treat an explicit request to run this skill as a request for full UI testing, including full reruns after repairs. Work in the task worktree. Read AGENTS.md and the code-review skill first. Respect runner locks on playhouse-ui, wait and retry contention, and leave live integrations and Linux out of scope.

## Establish a baseline

Record the revision and local changes. Run `time scripts/test-ui-tart.sh` from the repository root without filters. Preserve the exit status, console output, elapsed time and printed artifact directory for each run. Keep evidence outside the checkout. Distinguish queue and build time from test execution. Check the run’s `electron/results.json` against the expected UI cases. Account for intentional opt-in benchmarks separately. Investigate missing results, unexpected skips, interruptions and zero matches even on exit zero.

## Restore reliability first

- Group failures by earliest shared cause. Inspect the failed step, retained Playwright trace, app logs, fixtures and paired bridge contract. Separate VM or build failures from test and product defects. Recover infrastructure through supported runner options.
- Reproduce with `scripts/test-ui-tart.sh --case <id>`. Repeat intermittent cases and include adjacent or competing cases with repeated `--case` flags when order or contention matters. A passing retry still needs investigation. Compare available earlier runs for recurring failures.
- Fix the cause in the appropriate layer. Check for leaked state, shared paths, stale locators and races. Wait on observable readiness with bounded assertions. Preserve real user actions and end-state checks. Never hide failures with skips, retries, arbitrary sleeps, relaxed expectations or blanket timeout increases.
- Follow the repository code-review workflow for changes, including parity checks and required static reviews before running changed code. Exercise affected cases and repeat repaired flakes across fresh runs, recording pass counts. Continue through all failures.

## Reduce avoidable time even on green nights

Rank cases by attempt duration in the JSON report. Look for repeated costs across files as well as slow outliers. Inspect setup, app launches, navigation, polling and teardown. Use traces or temporary timing probes to locate costs when needed. Remove probes before final verification.

Choose improvements by likely wall time saved. Share helpers for duplicate code. To save execution time, eliminate redundant work or combine compatible checks in one journey when they share expensive setup and remain independently diagnosable with named steps. Keep separate cases where fresh state, failure isolation, provider differences or parallel execution matter. Preserve visible interactions and map every original assertion to its new location. Update paired annotations in app/tests and scripts/bridge_test_cases and Playhouse/BridgeTests/BridgeTestContracts.json together when contracts change.

Compare repeated focused timings under comparable conditions, summing original cases for a merge. Check full-suite elapsed time separately because workers overlap. Keep demonstrated improvements, discard speculative edits of your own and document remaining candidates.

## Confirm and report

After the last change rerun the entire unfiltered suite. If anything fails, resume diagnosis and repeat verification. An unchanged clean baseline can serve as the final run. Only report green for a complete passing run on the final tree with expected coverage and no unresolved flakes. If blocked, identify the exact blocker and unverified cases.

Report baseline and final counts, skips, elapsed times, artifact paths, causes and fixes, flake repetitions, and before/after timings for changed cases. Explain any coverage consolidation and flag noisy comparisons or remaining risks.
