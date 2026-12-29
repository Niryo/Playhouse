# Electron parity matrix and harness

The Electron UI replaces the native SwiftUI and GTK views one screen at a time. The native
UI, its CLI suite and its UI suites stay as the reference until Electron 17 signs off. This
folder tracks what has been ported and checks that nothing is lost on the way.

## The matrix

`matrix.json` is checked in and has one line per entry, so concurrent Electron tasks merge
cleanly.

- `owners` lists the Electron tasks that own a port.
- `suites` lists every current test suite with its runner, platform and what happens to it:
  `kept` (CLI, Core, unit, live, wire), `reference` (macOS XCUITest, GTK, installed package,
  native pixel comparisons, perf), or `replacement` (Playwright and Electron pixel diffs).
- `screens` lists every native screen with its states, its native view files and the pixel
  fixtures that capture it. Every file under `Playhouse/Views` (plus the terminal, diff and
  update views in `Playhouse/App`) belongs to one screen, and every screen fixture to exactly
  one screen.
- `cases` has every shared contract case ID (`Playhouse/BridgeTests/BridgeTestContracts.json`)
  with its `owner`, port `status` (`pending`, `partial` or `ported`), `replacement`
  (`playwright`, or `native-only` with a `note`), the native `platforms` that run it
  (`cli-macos`, `ui-macos`, `cli-linux`, `ui-linux`, `installed-linux`) and its pixel
  fixtures in `visual`. A port records its `playwright` file and the `expectationHash` of the
  shared expectation it implements; a partial port records what is `outstanding`.
- `visual` has every screen fixture (`scripts/screen-snapshots/fixtures.json`) and atom
  fixture (`atom:<id>`, `scripts/atom-snapshots/catalog-fixtures.json`) with its owner and its
  Electron gate: `pending`, `advisory` (measured, needs a `reason`), `tolerance`
  (`maxChannelDelta`, `maxChangedFraction`, optional `maxSizeDelta`) or `exact`; a
  `linuxAdvisory` reason keeps a gate that only macOS can meet as a measurement on Linux. An element
  crop whose native identifier holds `<id>` names the Electron test ID in `element`.
- `acceptedWeakening` lists deliberate coverage reductions (see below).

`scripts/check-electron-parity.py` derives `platforms`, `visual`, `playwright` and
`expectationHash`. Run it with `--write` after adding a contract case, a Linux registration, a
fixture or a Playwright port; it keeps every curated field and gives a new case a default
owner from its ID. Without arguments it fails when the matrix and the repository disagree,
when a native macOS CLI or UI case is missing, or when a port's annotation differs from the
shared contract. `--summary FILE` writes the outstanding ports by owner as Markdown.

## Reconciliation, completeness and the run ledger

- `baseline.revision` is where Electron 02 took the native baseline. `--reconcile` lists everything
  the native tree added since then (shared cases, test files and runners, visual fixtures, views)
  and where each one maps now.
- Every file that is, defines or runs a test (`TEST_ENTRY_POINTS` in the checker: runner scripts,
  case modules, checks, unit and Core tests, native and Playwright UI tests, installed cases, perf
  harnesses) must belong to a suite's `sources` or `entryPoints`. Without that the check fails, so a
  suite or runner added later can't go unmapped. A native or Playwright test that is not a shared
  case goes in `nonContractTests`, with its suite and a note.
- A case whose Linux side runs outside Playwright names that suite in `linuxCounterpart`. The
  update cases use `linux-update-electron`, which updates the installed .deb. Playwright leaves
  those specs out of Linux runs instead of skipping them.
- `--require-complete` fails while any shared case is `pending` or `partial`, and on any
  `test.skip`, `test.fixme` or `test.only` in a spec. Benchmarks (`bench_*`) are left out of runs by
  `playwright.config.ts` unless selected by name, so they never count as skipped.
- `scripts/run-every-suite.py` runs every suite on every platform in its `requiredPlatforms`, using
  the suite's real runner, and records the run in `suite-runs.json`. Each record holds the commands,
  the revision and whether the tree had local changes, start and finish times, the expected,
  executed, passed, failed, skipped and unavailable counts, per-case results, and log and artifact
  paths. `--case` and `--batch K/N` runs merge into the suite's record per case; `--step TEXT` reruns
  some steps of a suite without cases and keeps the others' records. The live UI cases need a Mac
  signed in to the providers: `PLAYHOUSE_LIVE_UI_ON_HOST=1`, only on the user's request, runs them on
  the host and records that command. The remote Linux
  runner stops each run after 45 minutes, so the GTK suite runs in batches. `--ledger` fails unless
  every suite has passed on each required platform, with every case it defines, and with nothing
  failed, skipped or unavailable. Linux suites record `unavailable` unless
  `PLAYHOUSE_ALLOW_LINUX_TESTS=1`.
  The Electron window's own live cases (`electron/tests/live-providers.spec.ts`, `live_*`) run through
  `scripts/test-electron-live.sh --provider claude|codex` under the same opt-in; other Playwright runs leave them out.
  A suite with a `notRequired` reason in the matrix (the original app's own UI suites, and the Linux, packaging, screenshot and performance runs) runs only when named with
  `--suite`, and `--ledger` doesn't ask for it.
- Every result also stores a fingerprint of the files it tests (`scripts/suite_inputs.py`): the product and
  shared test files of its suite, and the file its case is written in. `--ledger --fresh` lists the results
  recorded before those files last changed; rerun them before finishing a change. CI leaves `--fresh` out,
  since it would make every product change rerun every suite.
- CI runs `--require-complete --ledger`. A new shared case therefore needs a passing run of its
  Playwright, CLI and native UI cases (and its Linux registrations) merged into the ledger, for
  example `scripts/run-every-suite.py --suite playwright --case test_x`.

## Weakened coverage

CI runs `scripts/check-electron-parity.py --base <PR base or pushed parent>`. It reads every
suite at the base revision and fails when, since then:

- a shared case was removed, or a suite (macOS CLI, macOS UI, Linux CLI registration, GTK UI,
  installed package or Playwright) stopped running a case;
- a case has fewer assertions in any suite;
- a suite is newly marked `notRequired`, or requires a recorded run on fewer platforms (kind `suite`);
- a port status went back (`ported` → `partial` → `pending`);
- an Electron or native pixel gate loosened (a weaker mode or a larger tolerance) or a
  fixture was removed.

When a reduction is deliberate (a helper took over assertions, a case was merged), add an
entry naming the exact change and why, for example
`{"kind": "assertions", "id": "test_x", "suite": "ui-macos", "from": 12, "to": 9, "reason": "…"}`.
Kinds are `case` (`from` `present`, `to` `removed`; `suite` `contract` for the shared case),
`assertions`, `status` and `visual` (`suite` `electron` or `native`, `from`/`to` as the
failure prints them). An entry only matches that exact transition.

## Porting a case

1. Add or extend a spec under `electron/tests`. Name the test with the case ID and put the
   shared annotation right above it, exactly as the contract has it:

   ```ts
   // case-contract: test_x | <the shared expectation>
   test('test_x', async ({ playhouse }) => { … })
   ```

2. Use the `playhouse` fixture (`tests/support/playhouse.ts`): an isolated DEBUG profile with
   its own real GRDB store, preferences, worktree root and daemon socket, the app-bundled CLI
   (`cli`, `cliFailure`), the same seeding as the native cases (`createTaskFixture`,
   `seedTaskStatus`, committed Git fixtures from `repository`) and `launch()` for Electron.
   Use the native accessibility identifiers as `data-testid`s.
3. Port the native assertions. Mark the case `partial` with `outstanding` until every one is
   there, then `ported`; a port with fewer assertions than the macOS UI case needs a `note`.
4. Run `scripts/check-electron-parity.py --write`, then run the case in Tart. Linux runs are
   paused until the macOS migration is done (see "Linux tests are paused" in `AGENTS.md`); the
   second command is for when they resume:

   ```sh
   PLAYHOUSE_UI_SCREEN_WIDTH=1920 PLAYHOUSE_UI_SCREEN_HEIGHT=1200 \
     scripts/test-ui-tart.sh --electron --case test_x
   scripts/test-linux-remote.sh electron /tmp/fresh-output --case test_x
   ```

## Screens and pixel diffs

The Playwright port of `test_whole_screen_appearance` seeds the shared board of
`scripts/screen-snapshots/board-fixture.json` (the macOS and GTK cases spell out the same
board; the checker fails when they drift apart) and captures the window content at the native
1680 × 900 canvas and one pixel per point, and element crops at their own size, under the
native fixture IDs. A capture runs only on a display at least 1880 × 1100, as the native case.

What the system draws outside the page (the hover hint, the folder chooser, macOS's menu bar) is
read from the screen and driven with real input through `electron/tests/support/screen.ts`, which
has one backend per platform: the Accessibility API and `screencapture` on macOS (`systemUI.swift`),
and Openbox, `xdotool` and Pillow on the Linux runner's Xvfb (`x11.ts`). Call its helpers
(`bringToFront`, `pressCommandKey`, `pressEscape`, `movePointer`, `captureScreen`, `appMenus`) from
a case; `automation` and `systemUI` are macOS only. On Linux the case also runs under a desktop GTK
theme of unmistakable colors, none of which the app may show.

`compare.py <artifacts>` compares every fixture whose Electron gate is not `pending` with the
macOS references in `scripts/screen-snapshots/macos`, through the shared comparator, and writes
`comparison/report.html` with a `side-by-side.png` per fixture (the comparator labels the
Electron capture "Linux"). Both runners call it: the Tart runner on the host after the VM run,
the Linux runner in its container. It also fails when any of the case's fixtures, `pending` ones
included, has no capture. With `--atoms` both runners capture the atoms even after a failed case, so
a failed run still leaves that evidence. New fixtures start `advisory`; tighten each to a measured
`tolerance` once its screen matches.

Electron takes its window captures from the page, so they hold no traffic lights, and places its
window where the native case does, since the menu bar's menus show what lies under them. A popover
crop spans the native popover's window (13 points around its body), a help tag crop ends at its
border, and the Plugin Catalog is captured whole at the native window's size. Both sides
show UTC and US English. The references were captured on the day the limits were measured, so card
dates match; a run on another day differs by at most 0.24% on the fixtures with dates, which every
limit leaves room for. Message times and running timers follow each run's clock.

No screen fixture is `pending`. A `tolerance` there holds what was measured, so a screen can't
drift further away; its `reason` names what still differs and the task that owns it. That task
tightens the limit. The fixtures left `advisory` have no useful limit, for the `reason` each gives.

Atom fixtures (`atom:<id>`) compare the captures `capture-atoms.mjs` writes with `--atoms` under
`<artifacts>/atom_snapshots` against `scripts/atom-snapshots/macos`, into `comparison-atoms`,
with the same gates. Both sides hold a Spinner at the first of its 24 frames, and its fixtures
hold only the spinners, so their limit fails on a spinner one spoke out of phase.

## Native x86_64 package evidence

With explicit authorization for Linux tests, run from the worktree on the Mac.
Each mode requires a fresh destination. The dedicated runner serializes uploads,
builds and tests under the same lock as GTK. Each installed case runs in its own
rootless Podman container with Xvfb, a disposable signing key for the suite,
a loopback HTTPS feed and real APT installation and removal.

```bash
set -e
export PLAYHOUSE_ALLOW_LINUX_TESTS=1
results=$(mktemp -d /tmp/playhouse-amd64.XXXXXX)
for mode in installed electron-installed update electron-update; do
  scripts/test-linux-remote.sh "$mode" "$results/$mode"
done
python3 scripts/linux/package-evidence.py --collect "$results"
```

The installed modes accept repeated `--case ID` for diagnosis. Only a complete
run can populate `linux-amd64-runs.json`. CI checks this ledger against both
sets of contract annotations. The revision identifies the checkout base and
the snapshot hash includes unstaged source. Keep the results directories for
logs and screenshots. These runs provide no ARM64 certification. Continue to
use the separate ARM64 Docker and desktop procedures for release evidence.
