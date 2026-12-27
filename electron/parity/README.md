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
  (`maxChannelDelta`, `maxChangedFraction`, optional `maxSizeDelta`) or `exact`. An element
  crop whose native identifier holds `<id>` names the Electron test ID in `element`.
- `acceptedWeakening` lists deliberate coverage reductions (see below).

`scripts/check-electron-parity.py` derives `platforms`, `visual`, `playwright` and
`expectationHash`. Run it with `--write` after adding a contract case, a Linux registration, a
fixture or a Playwright port; it keeps every curated field and gives a new case a default
owner from its ID. Without arguments it fails when the matrix and the repository disagree,
when a native macOS CLI or UI case is missing, or when a port's annotation differs from the
shared contract. `--summary FILE` writes the outstanding ports by owner as Markdown.

## Weakened coverage

CI runs `scripts/check-electron-parity.py --base <PR base or pushed parent>`. It reads every
suite at the base revision and fails when, since then:

- a shared case was removed, or a suite (macOS CLI, macOS UI, Linux CLI registration, GTK UI,
  installed package or Playwright) stopped running a case;
- a case has fewer assertions in any suite;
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

`compare.py <artifacts>` compares every fixture whose Electron gate is not `pending` with the
macOS references in `scripts/screen-snapshots/macos`, through the shared comparator, and writes
`comparison/report.html` with a `side-by-side.png` per fixture (the comparator labels the
Electron capture "Linux"). Both runners call it: the Tart runner on the host after the VM run,
the Linux runner in its container. New fixtures start `advisory`; tighten each to a measured
`tolerance` once its screen matches.

Atom fixtures (`atom:<id>`) compare the captures `capture-atoms.mjs` writes with `--atoms` under
`<artifacts>/atom_snapshots` against `scripts/atom-snapshots/macos`, into `comparison-atoms`,
with the same gates.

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
