# Linux performance harness

The GTK app is much slower than the macOS app on the same screens. This harness measures how much, repeatably, so each performance change has numbers to beat and a budget to reach. It times the scenarios below on the optimized GTK build in Docker, at two board sizes, and the same scenarios on macOS in the Tart VM for reference.

## Running it

```sh
scripts/linux/perf/run.sh                       # both sizes, 5 runs, 10-minute soak (about 75 minutes)
scripts/linux/perf/run.sh --sizes small --runs 3 --soak-minutes 0 --idle-seconds 10   # a quick check
scripts/linux/perf/run.sh --only open_conversation,back_to_board                      # one scenario
scripts/perf/run-macos-tart.sh --out <dir>      # the macOS reference into the same results directory
python3 scripts/linux/perf/report.py <dir>      # the table again, with macOS beside Linux
```

`run.sh` builds this worktree's optimized snapshot in its dev container (the `RELEASE=1` build of `scripts/linux/dev/common.sh`), then for each size starts an isolated session (its own data directory, X display, D-Bus and openbox, as `scripts/linux/dev/sandbox.sh` does), seeds it, runs `driver.py` and copies the results out. It writes `linux-<size>.json` (every run and the summary), the app's frame log and app log per size, and `results.json` and `results.md` (median and p90 per scenario against the budget) to `--out`, by default `/tmp/playhouse-linux-dev/<key>/perf-<time>`. The display, window manager and bus exit with the run. The seeded data stays in the container under `/tmp/phperf/<size>` until the next run, so `profile.sh` can start a fresh session with it. When the driver fails, the runner still copies the available per-size results and diagnostic logs before returning the failure.

### Dedicated remote runs

Use separate fresh artifact directories for each profile and fixture size:

```sh
scripts/test-linux-remote.sh perf /tmp/cairo-small --sizes small
scripts/test-linux-remote.sh perf /tmp/cairo-large --sizes large
scripts/test-linux-remote.sh desktop-perf /tmp/native-small --sizes small
scripts/test-linux-remote.sh desktop-perf /tmp/native-large --sizes large
```

The first pair records the CI-like Xvfb/Openbox/Cairo baseline. The second
uses the home X11 compositor and hardware GL with container GTK and an
isolated app store. See [remote runner provisioning](linux-remote-runner.md).
Both paths use the same fixture driver and budget report, with five runs,
a ten-minute soak and 30-second idle samples by default. Keep the conditions,
build and driver logs, raw per-scenario JSON and app/frame logs together. A
budget comparison requires the default full run for each size. Failed or
incomplete measurements remain diagnostic artifacts.

Add the matching `macos-small.json` and `macos-large.json` reference files
to a copy of each completed Linux result set and rerun `report.py`. Identify
the reference revision and conditions beside the Linux revision and snapshot
hash. Keep native, Cairo, and any manual Wayland/fractional observations in
separate result sets.

### Historical desktop preflight

On 2026-12-18, the dedicated SSH target reported x86-64 Linux Mint 22.3 on
the Celeron N5105. The dedicated account had no graphical seat, no readable
and writable render node, and no GTK development metadata. This is an
environment difference (class e). The wrapper now uses home for both desktop benchmarks and screenshots.
Installed-package checks remain separate.

After activation, the home account had an unlocked X11 seat at 3840×2160
with a compositor, Mint-Y-Aqua theme and accelerated Mesa Intel UHD (JSL).
The host had GTK 4.14.5, below the 4.22 minimum, and lacked Swift and gtk4.pc.
The 16-task cold-start retry stopped before launch because the runner checks
for a seat owned by playhouse-test. That attempt produced no native timings.

### Parity 7.1 on the dedicated runner, 2026-12-19 UTC

The Celeron N5105 runner used GTK 4.22.4 and Swift 6.4.3 in rootless Podman. The
compared app code is the same as master `4fe8578f`, which refreshed screen references
only. Each completed profile used five repetitions per scenario, 30-second idle samples
and a ten-minute soak for each fixture size.

The CI-like Xvfb/Openbox Cairo profile recorded build `6c382ea5` and source archive
SHA-256 `813c033dc04571fde516eb24f5cfb88e2db0b7cb3423a2186c621d6036002e14`. The 16-task
fixture recorded 125 samples, 0 errors or timeouts, 0 GTK warnings and 13 soak loops.
The 150-task fixture recorded 125 samples, 0 errors or timeouts, 0 GTK warnings and 12
soak loops.

The accelerated X11 re-run was blocked at the SSH preflight. The earlier GL results
remain in the sections below.

Values are median / p90 in milliseconds unless marked. The macOS reference is the
historical Tart Debug run on `9334026` (2026-12-13). Hardware, build modes and revisions
differ.

| Scenario | Budget | Cairo 16 | Cairo 150 | macOS 16 | macOS 150 |
| --- | --- | --- | --- | --- | --- |
| Cold start: first painted board | ≤ 1,000 ms | 2377.6 / 2556.9 | 3008.9 / 3058.7 | – | – |
| Open a task's conversation | ≤ 150 ms | 3350.3 / 4720.9 | 3468.6 / 4034 | 564.1 / 776.7 | 916.2 / 1368.8 |
| Open the long conversation | ≤ 150 ms | 13988.3 / 14043.2 | 13932.5 / 14533.4 | 831.7 / 831.7 | 1260.2 / 1260.2 |
| Open Chat | ≤ 150 ms | 1250.9 / 1601.5 | 1310.5 / 1712.9 | 616.7 / 1084.1 | 1606.8 / 1966.7 |
| Open Settings | ≤ 150 ms | 618.9 / 763.6 | 691.4 / 1121.4 | 502.5 / 2018.8 | 529.2 / 1118.8 |
| Open the Done archive | ≤ 150 ms | 550.1 / 826.5 | 910.2 / 1598.7 | 974.5 / 1272.9 | 1406.9 / 1969.8 |
| Plugins menu: first painted frame | ≤ 100 ms | 45.5 / 52.9 | 47.5 / 54.2 | 363.4 / 393.6 | 567.5 / 592.9 |
| Model picker: first painted frame | ≤ 100 ms | 311.8 / 372.4 | 326.6 / 439.4 | 696 / 853.4 | 710.8 / 791.7 |
| Scroll the long transcript: last frame after last input | ≤ 50 ms | 490.1 / 845.1 | 777.6 / 861.5 | 117.8 / 662.5 | 157.4 / 663.5 |
| Keystroke to glyph, long conversation | ≤ 50 ms | 25.7 / 28.5 | 28.3 / 67 | 78.4 / 98.6 | 86.5 / 105.1 |
| Idle CPU on the board (app) | < 1% | 1.1% / 1.2% | 1.1% / 1.2% | 0.9 / 1.5% | 7.8 / 10.4% |
| Idle CPU on the board (daemon) | < 1% | 0.9% / 0.9% | 0.9% / 0.9% | 0.8 / 0.8% | 0.8 / 0.9% |
| App RSS change after soak | within 10% | +87.5% | +103.9% | +95.6% | +53.7% |

The runner reports contain the full scenario tables, resource samples, GTK logs and
rendering conditions.

### Parity 6.3 on the dedicated runner, 2026-12-19 UTC

Both profiles compiled and ran on `750f8488` with one prerequisite change.
Swift 6.4.3 optimized the force-trying GRDB row subscripts in
`BoardTaskManager.dependencyChoices` into a store shared between the result
and Swift error pointers. LLVM rejected that merge. Calling the throwing
`Row.decode` directly lets the existing read propagate errors. The reported
builds retain release `-O`, per-file compilation, LLVM verification, fixture
access via `-DDEBUG` and all shared animations.

The Intel Celeron N5105 ran GTK 4.22.4 in Podman. GL used the composited
home X11 seat at 3840×2160 with Mesa 26.2.4 Intel UHD JSL acceleration.
Cairo used Xvfb 1920×1200 and Openbox. The host-native playhouse-test
session was unavailable. Run `scripts/test-linux-remote.sh` with
`home-perf` or `perf`, a fresh output directory and
`--sizes small,large --runs 5 --soak-minutes 0 --only cold_start,open_conversation,model_picker,scroll_transcript`.
Each size had five launches and short opens, ten picker opens across both
conversation lengths and ten long transcript gestures in alternating
directions. No timeouts, lost presses or GTK warnings were recorded.

Median / p90 in milliseconds. The historical macOS reference is the
2026-12-13 Tart Debug run on `9334026` below. Dashes indicate unavailable
metrics. The Mac picker timestamp measures tracking or presentation.
Scroll settlement starts at the first input, the tail at the last input.

| Event | Budget | GL 16 | GL 150 | Cairo 16 | Cairo 150 | Mac 16 | Mac 150 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Board first paint | 1000 | 2519.8 / 4666.4 | 4052.2 / 4832.9 | 2362.5 / 2947.0 | 3886.9 / 3938.5 | – | – |
| Board settled | – | 3503.3 / 5732.7 | 5942.5 / 6916.5 | 3334.0 / 4124.5 | 5751.2 / 5974.8 | 2056.6 / 3287 | 8749.9 / 18999.3 |
| Short conversation first target paint | 150 | 700.4 / 1869.3 | 823.1 / 2012.6 | 690.0 / 1809.5 | 819.7 / 1935.8 | – | – |
| Short conversation settled | – | 3552.8 / 5133.8 | 2803.5 / 4205.7 | 3246.7 / 4930.3 | 3478.0 / 4302.8 | 564.1 / 776.7 | 916.2 / 1368.8 |
| Picker mapped | – | 215.5 / 240.5 | 244.8 / 257.9 | 219.2 / 236.0 | 240.1 / 255.3 | – | – |
| Picker first paint | 100 | 526.0 / 797.2 | 581.5 / 840.3 | 416.2 / 527.7 | 464.6 / 588.3 | 696 / 853.4 | 710.8 / 791.7 |
| Picker settled | – | 527.6 / 870.6 | 588.5 / 1197.3 | 530.7 / 553.3 | 552.0 / 965.6 | – | – |
| Scroll first frame | – | 122.6 / 205.5 | 37.4 / 247.2 | 118.9 / 202.1 | 39.0 / 248.4 | – | – |
| Scroll settled | – | 1011.0 / 1118.6 | 327.4 / 1162.5 | 1009.2 / 1116.9 | 471.0 / 1162.4 | – | – |
| Scroll tail | 50 | 803.0 / 914.1 | 122.5 / 957.1 | 805.8 / 913.0 | 267.5 / 959.1 | 117.8 / 662.5 | 157.4 / 663.5 |

All four median budgets failed at both sizes in both profiles. The measurements
separate three kinds of work.

* **Board and conversation construction.** The GL window first painted at
  707 / 703 ms (16 / 150 tasks). Board content arrived much later and grew
  with fixture size. Short opens recorded 62,772 / 42,622 SwiftCrossUI layout
  computations and 3,035 / 2,387 ms of main-loop stalls through settlement.
  GTK layout took 164 / 102 ms. The counters span the whole transition and
  cannot assign those stalls to the first target frame alone.
* **Picker mapping and drawing.** The shared composer and side chat use
  `ComposerModelPicker` → `AtomPopover`. GTK creates a content graph and
  commits it before calling `gtk_popover_popup`. Mapping already exceeded
  budget in every group. All four groups had 1,446 median layout computations
  and less than 10 ms median GTK paint time. These probes do not attribute
  the remaining delay specifically to CSS.
* **Transcript frame tail.** The transcript's `PHScrollView` wraps
  SwiftCrossUI's scroll view on Linux. Its discrete wheel handler updates
  the adjustment directly. Median main-loop stall time was zero for each
  group. The small fixture drew 42–42.5 median frames per gesture versus six
  on the large fixture. The last window frame may include other redraws.
  A scroll offset trace is needed to distinguish motion from trailing paints
  before changing native scroll behavior.

#### After sharing GTK custom button CSS, 2026-12-19 UTC

A separate optimized small Cairo run sampled CPU stacks at 21 ms intervals.
Of 1,976 samples, 53 included both `GtkCustomButton.loadCSS` and CSS provider
work. These stacks span the run and cannot allocate time to a specific frame.
SwiftCrossUI `ea04fca` shares the default display's provider across custom
buttons. Its existing equality guard skips identical loads. Color scheme
changes still reload the rules. This affects board, composer, side chat and
picker buttons without changing SwiftUI, animation or input handling.

Same fixtures, sample counts, environments, units and Mac reference as above.
The timed runs excluded the sampler. Neither profile logged GTK warnings
or timed-out actions.

| Event | Budget | GL 16 | GL 150 | Cairo 16 | Cairo 150 | Mac 16 | Mac 150 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Board first paint | 1000 | 2515.3 / 4744.5 | 4015.3 / 4740.5 | 2355.1 / 2852.2 | 3843.3 / 3891.9 | – | – |
| Board settled | – | 3481.7 / 5916.4 | 5874.2 / 6743.6 | 3316.5 / 3984.2 | 5652.0 / 5839.9 | 2056.6 / 3287 | 8749.9 / 18999.3 |
| Short conversation first target paint | 150 | 647.4 / 1813.2 | 722.4 / 1865.5 | 633.1 / 1775.8 | 714.6 / 1846.9 | – | – |
| Short conversation settled | – | 3365.5 / 3904.5 | 2793.0 / 4990.6 | 3029.0 / 4737.2 | 3556.9 / 4182.9 | 564.1 / 776.7 | 916.2 / 1368.8 |
| Picker mapped | – | 174.8 / 212.0 | 176.8 / 189.8 | 166.3 / 172.9 | 177.4 / 187.2 | – | – |
| Picker first paint | 100 | 370.4 / 772.1 | 380.4 / 761.3 | 311.0 / 365.6 | 323.6 / 388.2 | 696 / 853.4 | 710.8 / 791.7 |
| Picker settled | – | 657.4 / 940.5 | 530.0 / 877.8 | 706.6 / 1260.4 | 740.5 / 1264.9 | – | – |
| Scroll first frame | – | 88.4 / 138.9 | 92.2 / 162.5 | 87.0 / 136.5 | 91.8 / 145.1 | – | – |
| Scroll settled | – | 685.4 / 1048.2 | 969.2 / 1079.4 | 681.9 / 1049.3 | 691.9 / 1058.6 | – | – |
| Scroll tail | 50 | 479.2 / 843.8 | 764.2 / 872.6 | 478.2 / 845.9 | 488.2 / 855.0 | 117.8 / 662.5 | 157.4 / 663.5 |

Median picker first paint improved 25–35% and short conversation first
paint improved 7–13%. Board paint changed by less than 2%. Picker settlement
slowed in three groups. The scroll tail fell on the small fixture and rose on
the large one in both profiles. These are window frames, so they do not prove
that transcript motion continued. All four median budgets still miss.
The measurements do not isolate redundant layout passes, offscreen card
construction or popup graph lifetime from the remaining work.

#### Expanded epic rows, 2026-12-19 UTC

The large fixture expands a 12-task epic below the viewport. In the preceding
run, every first board frame mapped 35 task titles, including all 12 in the
epic. Ordinary column cards already used a lazy stack. The nested stack in
`EpicItemView` requested eager layout on both platforms. SwiftCrossUI built,
measured and committed the offscreen GTK card trees (class d, eager layout
cost). The shared composite now requests the existing lazy vertical
`AtomStack` for its keyed rows. SwiftUI uses LazyVStack and PHGtkStack uses
the fork's viewport-aware LazyVStack. Only expanded board epics use this
composite. No animation or platform override changed.

Same host, fixtures and historical Mac reference as above. Base `750f8488`
with the compilation fix, fork `ea04fca` and lazy epic rows. GTK 4.22.4 in
Podman on home X11 GL and on isolated Xvfb Cairo. Source archive SHA256
prefixes were `bca1069180ef` and `dbfef75fcc1c` respectively. Run
`home-perf` and `perf` with separate output directories and
`--runs 5 --soak-minutes 0 --only cold_start,open_conversation,model_picker,scroll_transcript`.
Values are median / p90 milliseconds. Each Linux column has five board and
short conversation samples, ten picker samples across short and long
conversations, and ten alternating scroll samples. No timeouts or GTK
warnings. This focused comparison excludes soak and idle sign-off.

| Event | Budget | GL 16 | GL 150 | Cairo 16 | Cairo 150 | Mac 16 | Mac 150 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Board first paint | 1000 | 2495.1 / 3263.7 | 3154.2 / 3941.2 | 2319.3 / 2907.9 | 3000.0 / 3040.1 | – | – |
| Board settled | – | 3462.6 / 4424.6 | 4428.2 / 5349.7 | 3272.9 / 4012.5 | 4260.8 / 4384.0 | 2056.6 / 3287 | 8749.9 / 18999.3 |
| Short conversation first target paint | 150 | 654.7 / 1810.6 | 679.6 / 1864.2 | 638.9 / 1757.1 | 668.5 / 1799.9 | – | – |
| Short conversation settled | – | 3382.8 / 3990.8 | 3603.4 / 4218.7 | 3008.3 / 4677.3 | 3130.5 / 4789.7 | 564.1 / 776.7 | 916.2 / 1368.8 |
| Picker mapped | – | 172.6 / 180.7 | 172.6 / 176.9 | 167.0 / 172.8 | 172.6 / 175.9 | – | – |
| Picker first paint | 100 | 363.2 / 757.2 | 378.9 / 756.5 | 316.4 / 368.8 | 320.0 / 383.6 | 696 / 853.4 | 710.8 / 791.7 |
| Picker settled | – | 818.5 / 1253.9 | 849.7 / 1261.6 | 739.7 / 1104.2 | 537.2 / 1106.7 | – | – |
| Scroll first frame | – | 91.4 / 139.9 | 91.7 / 145.2 | 85.9 / 136.3 | 92.4 / 146.1 | – | – |
| Scroll settled | – | 685.3 / 1049.7 | 690.7 / 1057.2 | 682.2 / 1047.3 | 692.8 / 1060.5 | – | – |
| Scroll tail | 50 | 480.6 / 845.2 | 486.1 / 852.6 | 478.8 / 843.8 | 489.4 / 856.8 | 117.8 / 662.5 | 157.4 / 663.5 |

All ten large launches mapped 23 titles. Median first-board layout counts
fell from 50,123 to 31,443 and commits from 11,154 to 8,038. Large-board
first paint improved 21% on GL and 22% on Cairo. Settlement improved 25%
on both. Small-board first paint changed by less than 2%, consistent with
its lack of an epic. The GTK expanded-epic case produced identical PNGs
before and after. That case covers visible membership and persisted
expansion. It does not scroll through all 12 benchmark rows.

All four budgets still miss. Large-board GL conversation settlement rose
from 2,793 to 3,603 ms and picker settlement from 530 to 850 ms. The
samples do not establish causality. Picker mapping alone exceeds 100 ms.
The popup shim constructs a fresh graph on open. Retaining it across
dismissal risks stale menu state and would not help the first opening.

The scroll tail combines two distinct populations. Upward median tails
were 839.5 / 845.3 ms (GL small / large) and 840.6 / 855.3 ms (Cairo).
Returning down took 117.2 / 126.5 ms and 116.7 / 124.3 ms respectively.
The GTK wheel handler sets the adjustment directly. Window frame logs
include overlay fades and other animations, so they cannot separate
scroll motion from subsequent painting. No motion was disabled.

### Home X11 GL benchmark, 2026-12-18

Run `scripts/test-linux-remote.sh home-perf OUTPUT --sizes small,large`
on the reserved desktop. This run used base `c6e8dc23` with the DRM driver
check updated. The Celeron N5105 ran Mint X11 at 3840×2160, scale 1, with
compositing and Mint-Y-Aqua settings. Rootless Podman supplied GTK 4.22.4
and Swift 6.4.3. This measures the optimized isolated fixture on the real
desktop. Host GTK and installed-package integration remain separate checks.

X11 exposed the Intel UHD GPU through `card0` instead of `renderD128`.
Both devices resolved to PCI 0000:00:02.0. For primary handles the driver
requires positive DRM render time from the app's fdinfo. It recorded 35.98
and 40.18 ms at startup. The Xvfb/Cairo profile is unchanged.

Both sizes completed five repetitions, 30-second idle samples and a ten-minute
soak. Each produced 125 samples without errors, timeouts or GTK warnings.
The report flags 19 of 24 budget rows. Values are median / p90 in ms unless
marked. The macOS comparison uses the historical Tart Debug run on `9334026`
(2026-12-13). Hardware, revisions and build modes differ.

| Metric | Budget | GL 16 | GL 150 | macOS 16 | macOS 150 |
| --- | --- | --- | --- | --- | --- |
| Cold board paint | ≤ 1000 | 2506.5 / 3290.4 | 4039.3 / 4904.7 | – | – |
| Short conversation settled | ≤ 150 | 3588.5 / 4091.6 | 3907.1 / 5541.8 | 564.1 / 776.7 | 916.2 / 1368.8 |
| Long conversation settled | ≤ 150 | 19957.5 / 20871.1 | 21700.7 / 22332.2 | 831.7 / 831.7 | 1260.2 / 1260.2 |
| Plugins first paint | ≤ 100 | 48.4 / 69.6 | 59 / 77.1 | 363.4 / 393.6 | 567.5 / 592.9 |
| Transcript scroll after input | ≤ 50 | 910.8 / 17877.4 | 112.3 / 124.6 | 117.8 / 662.5 | 157.4 / 663.5 |
| Long conversation keystroke | ≤ 50 | 29.2 / 33.6 | 29.9 / 32.3 | 78.4 / 98.6 | 86.5 / 105.1 |
| Idle board app CPU | < 1% | 1.1 / 1.2% | 1.1 / 1.3% | 0.9 / 1.5% | 7.8 / 10.4% |
| App RSS from startup to soak end | within 10% | +98.6% | +93.5% | +95.6% | +53.7% |

Long conversations ranged from 2.6 to 20.9 seconds on the small fixture
and 2.8 to 22.3 seconds on the large one. RSS rose mainly before the soak.
During the soak the app completed 11 and 10 navigation loops with growth
of 0.1 and 0.0 MB/min respectively.

### Remote Cairo baseline, 2026-12-18

Both fixtures completed on the Celeron N5105 using master `c8b23e15` plus the
runner changes, rootless Podman with Ubuntu 26.04.1, Swift 6.4.3, GTK 4.22.4,
Xvfb at 1920×1200, Openbox and GSK Cairo. The build used Swift release `-O`
with per-file optimization and `-DDEBUG` for fixture isolation. Each size used
five repetitions, 30-second idle samples and a ten-minute soak. The archive
SHA-256 was `bd724833927a9946a0d74ebd54f9a1080a64a948ca65116640929e381ce4ee64`.

Selected values are median / p90 except RSS change. The macOS values are the
2026-12-13 Tart Debug reference on `9334026` from the historical baseline below.
They provide context across different revisions, builds and hardware.

| Metric | Budget | Remote Cairo 16 | Remote Cairo 150 | macOS 16 | macOS 150 |
| --- | --- | --- | --- | --- | --- |
| Cold board paint | ≤ 1,000 ms | 2,344.7 / 2,398.9 ms | 3,900.9 / 4,042.7 ms | – | – |
| Open a short conversation, settled | ≤ 150 ms | 3,534.1 / 4,825.0 ms | 3,802.7 / 4,275.4 ms | 564.1 / 776.7 ms | 916.2 / 1,368.8 ms |
| Open the long conversation, settled | ≤ 150 ms | 19,831.6 / 22,148.5 ms | 22,268.6 / 22,548.6 ms | 831.7 / 831.7 ms | 1,260.2 / 1,260.2 ms |
| Plugins menu, first paint | ≤ 100 ms | 46.6 / 53.4 ms | 51.2 / 53.8 ms | 363.4 / 393.6 ms | 567.5 / 592.9 ms |
| Scroll long transcript, after last input | ≤ 50 ms | 807.8 / 919.3 ms | 696.2 / 970.3 ms | 117.8 / 662.5 ms | 157.4 / 663.5 ms |
| Keystroke in long conversation | ≤ 50 ms | 28.8 / 28.9 ms | 27.7 / 28.7 ms | 78.4 / 98.6 ms | 86.5 / 105.1 ms |
| Idle board CPU, app | < 1% | 1.1 / 1.2% | 1.2 / 1.2% | 0.9 / 1.5% | 7.8 / 10.4% |
| Idle board CPU, daemon | < 1% | 0.9 / 0.9% | 0.9 / 1.0% | 0.8 / 0.8% | 0.8 / 0.9% |
| App RSS change after soak | within 10% | +92.5% | +88.5% | +95.6% | +53.7% |

Each fixture recorded 125 scenario samples, zero errors or timeouts, and zero
GTK warnings. The app stayed up through both soaks, completing 11 and 9 loops.
Cold board paint, every measured screen switch, several popup and scroll
timings, app idle CPU and app RSS growth missed their budgets on both sizes.
The raw evidence includes both fixture JSON files, frame and app logs,
`conditions.txt`, and `comparison.md` with the full table and historical macOS
reference.

Compare numbers only from runs under similar load. The Docker VM (6 CPUs) is shared with other worktrees' Linux runs, and a Tart run on the same host starves it; the harness doesn't check for either. Run the macOS reference after the Linux runs, not during them.

### Fixtures

`scripts/linux/perf/fixture-layout.json` describes both boards, and `seed.py` creates them through the real CLI and daemon, deterministically (the same titles, columns, labels and conversations every time):

- **small**: 16 tasks (Backlog 5, In Progress 3, Waiting Response 2, Review 4, Done 2) and one label.
- **large**: 150 tasks (Backlog 50, In Progress 14, Blocked 6, Waiting Response 10, Review 40, Done 30), an expanded epic of 12 Backlog tasks and four labels.

Both have three short conversations (two turns each, from the `codex-fixture-ui` fixture) and one long one: three turns of the long-history Codex fixture (`codex-fixture-long-history-success`), sixty replies each, 183 messages. Done tasks fill the Done archive. The New Task scenario adds an empty task each time it runs, so a session's board grows by a few tasks during a run; `run.sh` seeds a fresh session every time.

### How it times

With `PLAYHOUSE_LINUX_PERF=<path>`, the GTK app appends an event log there ("Performance log" in `Playhouse/Platform/LinuxGtk/shim.h`, installed by `Playhouse/LinuxApp/LinuxPerfLog.swift`); without it nothing is installed. Every line carries a `CLOCK_MONOTONIC` timestamp:

- `render`: a frame clock finished a frame that drew a window or a popup (from an emission hook on `GdkSurface::render` and the clock's `after-paint`), with the SwiftCrossUI layout computations, commits and text measurements since the previous frame (the fork's `LayoutStats`), and the time the frame clock spent in GTK's own `layout` (measure and allocate) and `paint` (snapshot and render) phases. Whatever else a stall holds is the app's own work on the main loop: SwiftCrossUI building, laying out and committing nodes, and GTK creating and destroying their widgets. `PLAYHOUSE_GTK_DUMP` resets the layout counters every two seconds, so don't combine the two.
- `map`/`unmap`: a widget whose identifier starts with one of `PLAYHOUSE_LINUX_PERF_WATCH`'s prefixes was mapped or unmapped, so a scenario knows its target screen is up.
- `surface-mapped`: a popup's X window was mapped (before its first frame, it shows black).
- `stall`: the main loop ran nothing else for more than 100 ms; `beat`: it is free (every 250 ms).
- `mark`: points the app reports itself (`lifecycle-ready`, `plugins-loaded`), and each change of the window's activity as its views see it (`window-active`, `window-inactive`).
- `where`, then `located`: on `SIGHUP`, the current bounds of every mapped watched widget.

`driver.py` sends input straight to the X server with XTest and takes its time just before, on the same clock. It finds the controls it presses from the app's `where` lines, not from the accessibility tree: once a client reads the tree, GTK sends a D-Bus message for every later change to what it read. The first version of the harness read the tree, and those messages took about 45% of the app's busy main-thread time in every scenario (an idle board with no client reading spent none), made a keystroke five times slower and the idle board's CPU three times higher, added up to about 15% to the large board's screen switches, and made GTK lose presses after a popover closed. A person without a screen reader pays none of that, so the harness doesn't either. A screen reader user does; measuring that is a separate question. The driver still knows which screen is up from the `map` and `unmap` lines. For each scenario it reports:

- **first**: the first frame after the input.
- **target**: the first frame after the scenario's watched widget maps or unmaps. A timeout can record the event time if there is no later frame.
- **target_paint**: the first top-level window paint after the watched event. A targeted switch requires this paint before it can settle.
- **settled**: the last frame before the app went quiet (no frame and no stall for 0.5 s while the main loop kept beating). This is the number the budgets use for screen switches.
- **frames**, **layouts**, **stall_ms**: frames painted until settled, the layout computations in them, and the main-loop time spent in stalls.
- **gtk_layout_ms**, **paint_ms**: GTK's measure and allocate, and its snapshot and render, in those frames (in each run's record, not the summary table).
- **popup_first** and **popup_mapped**: for menus and popovers, the first frame drawn in the popup, and when its window appeared (black until that frame).
- **after_last_input**: for scrolling, the last frame after the last of 10 wheel notches sent over 200 ms.
- **lost_presses**: counts a conversation press that never reaches its target or a popup press that required a retry. Popup probes can retry once. Each conversation trial measures one press.

Each scenario runs 5 times (`--runs`). The idle samples measure CPU time from `/proc` with the beat timer paused (`SIGUSR1`/`SIGUSR2`), so the measurement adds no wakeups. GTK's caret blink is off in the session (it paints a frame every half second in a focused text field), so the idle numbers in a conversation exclude it.

### The macOS reference

`scripts/perf/run-macos-tart.sh` runs `testPerformanceHarness` (`Playhouse/PlayhouseUITests/PlayhouseUITestPerformanceHarness.swift`) in the shared Tart VM through `scripts/test-ui-tart.sh --perf-reference`. It is not a contract case: the normal UI runs select contract cases by name and never run it, and it skips itself without `PLAYHOUSE_PERF_HARNESS`. It seeds the same fixture through the CLI and drives the same scenarios with XCUITest. With `PLAYHOUSE_PERF_LOG` (debug builds only, `Playhouse/App/PerfHarnessLog.swift`) the app logs the events it dispatched (with their own timestamps) and every main run loop pass of 2 ms or more, on `CLOCK_UPTIME_RAW`. Core Animation commits a pass's frame at its end, so the end of the last pass after an input is the macOS **settled**. A guest sampler (`scripts/perf/sample-processes.py`) records CPU time, RSS and threads every second, and `scripts/perf/macos_report.py` turns the logs into `macos-<size>.json` in the Linux summary's shape.

The macOS reference is a Debug build (the UI test build), in a VM without a GPU, and its passes include the accessibility work XCUITest's own waits cause, so its numbers are an upper bound. A menu's **popup_first** on macOS is when the menu began tracking or the popover finished showing.

### Finding the hotspots

```sh
scripts/linux/perf/profile.sh large open_conversation --runs 10 --seconds 30
```

`profile.sh` repeats one scenario in the session `run.sh` left, and samples the app's main thread every 20 ms with lldb from a sidecar container sharing the dev container's PID namespace (ptrace inside the container is blocked by Yama), as the `linux-ui-tests-remaining-bottleneck` note describes. The sidecar reaches the app's binaries through `/proc/<pid>/root`, so frames are symbolicated. `sample-main-thread.py` leaves out samples where the main loop waits for events and prints the busy samples by category (SwiftCrossUI layout, update and commit, GSK rendering, GTK measure and allocate, Pango, the AT-SPI bridge), the composites and atoms on the stack, and the hottest functions by inclusive and self samples. It writes the stacks to `stacks.folded`, in the format flame graph tools read. Each sample stops the app for a moment, so a profiled run is slower than a measured one; use profiles to attribute time, never to time anything.

## Budgets

| What | Budget |
| --- | --- |
| Cold start to the first painted board, and to the plugin sidebar rows | 1 s |
| A screen switch (open a conversation, Back, Chat, Settings and back, New Task, the Done archive), until settled | 150 ms |
| A menu's or popover's first painted frame | 100 ms |
| Scrolling: the last frame after the last input | 50 ms |
| A keystroke to its glyph in the composer | 50 ms |
| Idle CPU, app and daemon each, on the board and in a conversation | under 1% of a core |
| RSS after the 10-minute soak | within 10% of RSS after start |
| GTK warnings in the log | none |

## Baseline

Measured on 2026-12-13 on master (`9334026`) plus this harness, which changes nothing when its environment variables are unset. Linux: the optimized GTK snapshot (`RELEASE=1`) in the dev container on a 6-CPU, 11.7 GB Docker VM on an Apple silicon Mac, Xvfb at 1920×1200, the cairo renderer, openbox, caret blink off, no accessibility client. macOS: the Debug UI test build in the `playhouse-ui` Tart VM. Each scenario ran 5 times (cold start 5 launches, scrolling 10 gestures, model picker 10 opens, the long conversation opened once per size); the soak was 10 minutes. Other worktrees' Swift builds shared the Docker VM during the runs, which widens the p90s (Open Chat, cold start settled). Compare medians from runs under similar load.

| Scenario | Linux small (16 tasks), median / p90 | Linux large (150 tasks), median / p90 | macOS small, median / p90 | macOS large, median / p90 | Budget |  |
| --- | --- | --- | --- | --- | --- | --- |
| Cold start: first window paint | 176.5 / 293.7 ms | 183.1 / 352.5 ms | 496.1 / 865.4 ms | 420.3 / 647.4 ms |  |  |
| Cold start: first painted board | 1232.4 / 1458.4 ms | 3567.6 / 4036.4 ms | – | – | ≤ 1000 ms | ❌ |
| Cold start: Scheduled Tasks row | 2600.4 / 2696.7 ms | 8442.7 / 9014.4 ms | – | – | ≤ 1000 ms | ❌ |
| Cold start: Agents info row | 2766.8 / 2960.6 ms | 8821.8 / 9383 ms | – | – | ≤ 1000 ms | ❌ |
| Cold start: settled | 4693 / 5055.8 ms | 17377.8 / 26880.1 ms | 2056.6 / 3287 ms | 8749.9 / 18999.3 ms |  |  |
| Open a task's conversation | 2134.2 / 2742.2 ms | 3914.2 / 4210.4 ms | 564.1 / 776.7 ms | 916.2 / 1368.8 ms | ≤ 150 ms | ❌ |
| Open the long conversation | 4260.1 / 4260.1 ms | 5760.7 / 5760.7 ms | 831.7 / 831.7 ms | 1260.2 / 1260.2 ms | ≤ 150 ms | ❌ |
| Back to the board | 1102.7 / 1964.1 ms | 5022.6 / 5685.5 ms | 1192.2 / 1278.3 ms | 26.9 / 2097.9 ms | ≤ 150 ms | ❌ |
| Open Chat | 1454.6 / 3630.8 ms | 4140.1 / 10575.8 ms | 616.7 / 1084.1 ms | 1606.8 / 1966.7 ms | ≤ 150 ms | ❌ |
| Close Chat | 1053 / 1381.5 ms | 3955.4 / 4875.2 ms | 354.5 / 468.1 ms | 874.3 / 1536.9 ms | ≤ 150 ms | ❌ |
| Open Settings | 1063.7 / 1135.8 ms | 3470 / 3827.6 ms | 502.5 / 2018.8 ms | 529.2 / 1118.8 ms | ≤ 150 ms | ❌ |
| Settings back to the board | 1048.4 / 1474 ms | 3785.3 / 4187.2 ms | 350.8 / 660.1 ms | 332.9 / 447 ms | ≤ 150 ms | ❌ |
| New Task until the composer shows | 2587.5 / 3166.1 ms | 7201.3 / 8385.8 ms | 679.7 / 1054.9 ms | 987.5 / 1681.2 ms | ≤ 150 ms | ❌ |
| Open the Done archive | 1536.4 / 2519.1 ms | 6938.6 / 6998.1 ms | 974.5 / 1272.9 ms | 1406.9 / 1969.8 ms | ≤ 150 ms | ❌ |
| Card context menu: first painted frame | 1153.7 / 1210.9 ms | 5260.8 / 5403.9 ms | 20.2 / 25.5 ms | 35.1 / 39.4 ms | ≤ 100 ms | ❌ |
| Plugins menu: first painted frame | 1088.7 / 2300.5 ms | 5312.8 / 5621.6 ms | 363.4 / 393.6 ms | 567.5 / 592.9 ms | ≤ 100 ms | ❌ |
| Scheduled Tasks popover: first painted frame | 1406 / 3406.9 ms | 5744.6 / 6253.2 ms | 562.6 / 663.3 ms | 614.5 / 685.6 ms | ≤ 100 ms | ❌ |
| Model picker: first painted frame | 1685 / 2409.6 ms | 1192.4 / 1633.7 ms | 696 / 853.4 ms | 710.8 / 791.7 ms | ≤ 100 ms | ❌ |
| Scroll the board: last frame after last input | 7.3 / 1093.9 ms | 14193.4 / 15305.3 ms | 124.1 / 458.5 ms | 137.6 / 1774.5 ms | ≤ 50 ms | ❌ |
| Scroll the board: frames | 1.5 / 30 | 3.5 / 7 | 5 / 9 | 9 / 16 |  |  |
| Scroll the long transcript: last frame after last input | 679 / 1970.2 ms | 682.4 / 1161.3 ms | 117.8 / 662.5 ms | 157.4 / 663.5 ms | ≤ 50 ms | ❌ |
| Scroll the long transcript: frames | 7.5 / 25 | 11.5 / 25 | 5 / 9 | 5 / 11 |  |  |
| Keystroke to glyph, short conversation | 18.6 / 81.7 ms | 12.7 / 21.1 ms | 49.6 / 56.5 ms | 57.4 / 61.1 ms | ≤ 50 ms | ✅ |
| Keystroke to glyph, long conversation | 17.3 / 62.6 ms | 11 / 11.6 ms | 78.4 / 98.6 ms | 86.5 / 105.1 ms | ≤ 50 ms | ✅ |
| Idle CPU on the board (app) | 1 / 3.8 % | 3 / 4.5 % | 0.9 / 1.5 % | 7.8 / 10.4 % | ≤ 1 % | ❌ |
| Idle CPU on the board (daemon) | 0.3 / 1.2 % | 0.4 / 0.6 % | 0.8 / 0.8 % | 0.8 / 0.9 % | ≤ 1 % | ✅ |
| Idle CPU in a conversation (app) | 0.3 / 0.7 % | 0.1 / 0.7 % | 0 / 1.9 % | 0.1 / 1.2 % | ≤ 1 % | ✅ |
| Idle CPU in a conversation (daemon) | 0.4 / 0.9 % | 0.2 / 0.3 % | 0.4 / 0.5 % | 0.5 / 1.7 % | ≤ 1 % | ✅ |

| Resource | Linux small | Linux large | macOS small | macOS large |
| --- | --- | --- | --- | --- |
| App RSS after start (MB) | 349 | 673 | 204 | 356 |
| App RSS after the soak (MB) | 1028 | 4015 | 399 | 547 |
| Daemon RSS after start (MB) | 86 | 86 | 45 | 48 |
| Daemon RSS after the soak (MB) | 75 | 104 | 46 | 49 |
| App threads after start | 45 | 57 | 17 | 10 |
| App threads after the soak | 46 | 60 | 16 | 12 |
| Soak navigation loops | 8 | 5 | 34 | 21 |
| App RSS growth during the soak (MB/min) | – | 68.3 | – | – |
| App exit status during the soak (killed if set) | – | – | – | – |
| GTK warnings in the log | 3300 | 2482 | – | – |

GTK warnings, small: 2779× `Gtk-WARNING: Trying to measure GtkPassthroughFixed Nx… for width of N, but it needs at least N`; 521× `Gtk-WARNING: Trying to measure GtkLabel Nx… for width of N, but it needs at least N`
GTK warnings, large: 2089× `Gtk-WARNING: Trying to measure GtkPassthroughFixed Nx… for width of N, but it needs at least N`; 393× `Gtk-WARNING: Trying to measure GtkLabel Nx… for width of N, but it needs at least N`

Reading the table:

- **Every screen switch and menu misses its budget, by 7–21× on the small board and 12–57× on the large one.** The time goes into relaying out the whole board after the change, so it grows with the board: Back takes 1.1 s on 16 tasks and 5.0 s on 150. See Hotspots.
- **Cold start** paints the window at about 180 ms, but the window shows a spinner until the board's first frame at 1.2 s (small) or 3.6 s (large). The plugin sidebar rows arrive 1.4 s later on the small board and 5 s later on the large one: plugins finish loading right after the board (`plugins-loaded`), and the rows wait for the next relayout of the whole window.
- **Menus**: the popup's X window maps within 20–400 ms, but its first frame waits for the relayout, so it shows black for about a second (small) or five seconds (large). On macOS the card menu shows in 20–35 ms.
- **Scrolling** a 40-card column on the large board lays the board out again at every notch: the last frame comes 14 s after the last notch. The transcript's last frame comes 0.7 s after it. The small board's columns fit on screen, so its scroll mostly moves nothing.
- **Keystrokes** meet the budget (11–19 ms median). Before the harness stopped reading the accessibility tree they took about 100 ms, the cost a screen reader user pays (Hotspots, item 9).
- **Idle CPU** on the board is 1% (small) and 3% (large) of a core, from the cards' 1 Hz elapsed timers relaying out the board each second. A conversation idles at 0.1–0.3%. The daemon stays under 1%.
- **Memory** grows without bound: see Hotspots, item 6. macOS grows too in its soak (204 to 399 MB over 34 loops), much less per loop.
- **The macOS column is an upper bound, not the target.** It is a Debug build in a VM without a GPU. XCUITest reads the accessibility tree after every action, and the app's work answering it lands in the measured passes: that is why macOS Back on the small board reads 1.2 s, when the same press on the large board settles in 27 ms in most runs. Its menu first frames (`NSMenu` tracking, `NSPopover` shown after its animation) and keystrokes are closer to what a person sees. The Plugins menu is timed from the harness's marker, since a menu bar click never reaches the app.


## Screen switches after Linux parity 2.2

Measured on 2026-12-13, same setup as the baseline, 3 runs per scenario (medians). Layout counts don't depend on the Docker VM's load, so they compare across runs; times do only under similar load.

| Switch, large board (150 tasks) | Layouts before → after | Settled before (baseline) → after |
| --- | --- | --- |
| Open a task's conversation | 143k → 168k | 3.9 s → 3.3 s |
| Back to the board | 396k → 267k | 5.0 s → 3.9 s |
| Open Chat | 429k → 56k | 4.1 s → 2.2 s |
| Close Chat | 394k → 24k | 4.0 s → 1.1 s |
| Open Settings | 409k → 19k | 3.5 s → 1.4 s |
| Settings back to the board | 398k → 3.7k | 3.8 s → 0.4 s |
| New Task until the composer shows | 995k → 188k | 7.2 s → 3.3 s |

What changed: a reuse boundary around each board column and card, the GTK window keeping the whole board behind `.equatable()`, and the fork reusing a clean node's final layout at any proposal it was laid out at since its last commit (see "Layout reuse" in `docs/linux-ui-porting.md`). On the small board, Settings back to the board settles in 124–175 ms.

What still costs, for the next tasks: Back builds the whole board again (about four layouts per node on a fresh build, about ten `GtkFixed` per atom from wrapping modifiers, and GTK stacks ignore `lazy`), and opening a task tears it down (about 1 s on the large board); `TaskConversationView` has no reuse boundaries inside it, so each state its open sets lays out the whole conversation again. (These numbers predate Linux parity 3.4, whose `AtomTabs` builds only the chosen Settings tab on GTK instead of stacking both.)

## Popups and cold start after Linux parity 2.3

Measured on 2026-12-14, same setup as the baseline, 5 runs per scenario (medians / p90). Two other worktrees' Swift builds shared the Docker VM during both runs, so compare the times only with each other; the layout counts don't depend on load.

| Scenario | Small before | Small after | Large before | Large after |
| --- | --- | --- | --- | --- |
| Card context menu: first painted frame | 1669 / 2294 ms | 124 / 126 ms | 11438 / 13367 ms | 218 / 436 ms |
| Plugins menu: first painted frame | 2148 / 2612 ms | 32 / 44 ms | 10261 / 11066 ms | 121 / 161 ms |
| Scheduled Tasks popover: first painted frame | 2382 / 4192 ms | 149 / 184 ms | 13262 / 13879 ms | 666 / 761 ms |
| Layouts until the card menu's first frame | 99,233 | 405 | 546,673 | 336 |
| Layouts until the Scheduled Tasks popover's first frame | 110,700 | 4,330 | 561,090 | 4,858 |
| Cold start: first painted board | 1431 / 2259 ms | 1520 / 1932 ms | 5564 / 9652 ms | 4258 / 4858 ms |
| Cold start: Scheduled Tasks row | 1716 / 2909 ms | with the board | 6425 / 11036 ms | with the board |
| Cold start: Agents info row | 1869 / 3159 ms | with the board | 7212 / 12038 ms | with the board |

- **Popups.** Every menu and popover is an autohide GTK popover, whose X11 keyboard grab made the window inactive; the GTK backend turned each activity change into a new scene phase for the whole window, which no reuse boundary survives, so the window was laid out again before the popup's first frame (the "Window activity and popups" pitfall in `docs/linux-ui-porting.md`). The fork now keeps a window with its own popover open active. What remains is the popup's own work: the card menu builds its rows and its popover on each right-click, and the Scheduled Tasks popover builds its plugin content (about 4,000 layouts and 700 widgets) before it maps, so it never shows an empty surface.
- **Cold start.** The plugin list and the saved agent usage are read as the app launches, and the board is built once both are in (at most 1.5 s), so the sidebar's Scheduled Tasks row and Agents info come with the board's first frame instead of a second pass over the board later. With the daemon not yet running, waiting for it moves the board's build back by about 0.15 s. The board's build itself is unchanged: on the large board it creates about 44,000 `GtkFixed` wrapper widgets (each atom's modifiers) and computes about 266,000 layouts (`perf` profile: node construction about 22%, SwiftCrossUI layout 43%, commit 21%, page faults 12%), which is the remaining cost of a fresh board here and when going Back.

## Idle, memory, scrolling and long conversations after Linux parity 2.4

Measured on 2026-12-14, same setup as the baseline, 3 runs per scenario (medians), a 4-minute soak, before on master (`6827a03`, Linux parity 2.3) and after with this change.

| Scenario | Small before | Small after | Large before | Large after |
| --- | --- | --- | --- | --- |
| Idle CPU on the board (app) | 3.2 % | 0.8 % | 5.0 % | 1.1 % |
| Idle CPU on the board (daemon) | 0.9 % | 0.3 % | 0.5 % | 0.8 % |
| Idle CPU in a conversation (app) | 0.7 % | 0.3 % | 0.3 % | 0.6 % |
| Layouts on an idle board, per 2 s | – | – | 700–970 | 0 |
| Scroll the board (large): last frame after last input | 12534 ms (the harness's off-screen pointer) | – | – | 649 ms (GTK's wheel animation; the content settles within 200 ms) |
| Scroll the long transcript: last frame after last input | 593 ms | 237 ms | 596 ms | 200 ms |
| Scroll the long transcript: layouts per gesture | 35k–111k | 0–32k | – | – |
| Open the long conversation | 2905 ms | 2793 ms | 8610 ms | 3894 ms |
| Open a task's conversation | 2690 ms | 2451 ms | 4105 ms | 3201 ms |
| Back to the board | 1268 ms | 1064 ms | 4786 ms | 3727 ms |
| Keystroke to glyph, long conversation | 31.6 ms | 25.4 ms | 19.5 ms | 17.4 ms |
| App RSS after start | 370 MB | 355 MB | 693 MB | 681 MB |
| App RSS after the soak | 525 MB | 449 MB | 1539 MB | 800 MB |
| App RSS growth during the soak | 5.3 MB/min | 1.7 MB/min | 27.1 MB/min | 14.8 MB/min |
| malloc growth per open-and-Back (small) | 5.6 MB | 0.9 MB | – | – |
| GTK warnings in the log | 1121 | 0 | 1039 | 0 |

- **Idle.** The idle board laid out each running card's clock every second and repainted the window: GTK's `PHTimelineView` sets a state per tick, and SwiftCrossUI doesn't compare the rebuilt label with the shown one as SwiftUI does. The card's clock now says when its text next changes (`.changes(next:)`, `WorkingDuration`), once a minute past the first. The store's change signal on Linux backed its inotify watch with a 3-second timer that called every observer (the monitors sidebar read `monitor.list` and re-rendered each time); it now calls them only when a watched file changed. The Agents info section re-lays out on its 30-second tick only when what it shows changed.
- **Board scrolling.** A real wheel scroll on the board does no SwiftCrossUI layout: the content moves within 50 ms of the last notch. The large board's last frame comes about 650 ms later because GTK animates the wheel and repaints unchanged pixels until it ends (with animations off, 59 ms). The baseline's 12.5 s (and 2.9 million layouts) was the harness: it hovered the column's center, off screen on a 4,371-pixel column, so the wheel reached the desktop and openbox switched desktops, laying the whole window out each time. The driver now hovers the visible part, and a scroll that paints nothing (a column that fits) counts as settled.
- **Transcript scrolling.** The conversation kept the top visible row in a state, and each change of it laid out the whole conversation. It lives in the scroll controller now. Revealing an older batch still lays out the whole conversation: `TaskConversationView` has no reuse boundaries inside it yet (keeping its header and composer needs a key covering their popovers and untracked runtime reads).
- **Memory.** Most of the growth was native Observation keeping every tracking whose properties never change (about 0.8 KB per body evaluation, for the observed object's life); the fork ends a node's trackings when it lays out again or goes away. Label text set through a GObject property leaked its string, and each widget's own CSS provider leaked; both are released now. About 0.9 MB per open-and-Back remains on the small board, after a one-time 18 MB the first time a conversation opens.
- **Warnings.** SwiftCrossUI rounded child positions up as well as sizes, so a stack's last child ended a pixel past its parent; positions round down now. A sized container measured as its children's extents, so a child animating past it (a sidebar sliding out) made the window's minimum exceed it each frame; it measures as its size now, and the window's root asks its child's height at a width the child can take. The rich label measured its text for a 1-pixel probe below its minimum width.
- **Budget.** Idle CPU is at the budget (0.3–1.1 %; what remains is the 30-second Agents info tick and the daemon's usage refresh). Memory: an open-and-Back on the small board grows malloc's bytes in use by under 1 MB (`PLAYHOUSE_GTK_DUMP`'s `malloc=`), and RSS after the soak stays within 10% of the soak's first loop; the large soak still misses that (15 MB/min). Screen switches and the long conversation still miss theirs: what remains is construction (Back rebuilds the board, opening tears it down), as the 2.3 section describes.

## Screen switch follow-up (5.3)

The replacing Page keeps the board widgets mounted in GTK and sizes from the active child. Back disposes of the task conversation and shows the existing board. The small GNOME fixture had 5,588 fixed containers on the board before and 4,787 afterward. A sampled task-title widget had a different address after Back in the baseline and the same address after Back in the updated app. With a task open, retaining the hidden board brings the total from 3,819 to 7,569 fixed containers. Back returns it to 4,787. The board and conversation screenshots show the same layout and icon rendering, with fresh fixture timestamps.

The GTK atom layout now combines padding, flexible and fixed frames, fixed size, and common effects in a single frame. The axis of a plain stack is a value instead of another view-builder branch. These changes affect all screens built from these atoms. The conversation's model picker, provider availability, and context mode now use observable state read by the controls and labels that display them. The same presentation state serves Claude and Codex.

Medians in milliseconds from three runs. Docker uses the epic's 4.1 baseline (GTK 4.22, Xvfb, openbox and cairo). The guest pair uses a fresh baseline and updated snapshot with two vCPUs, GTK 4.24.1, and GNOME on Xwayland at 1920×1200. These guest numbers use the same display session and should be compared within this table. Both hosts were doing other work. Switch rows time through the last painted frame and the cold-start row uses first board paint.

| Scenario | Docker small | Docker large | GNOME guest small |
| --- | ---: | ---: | ---: |
| Open a task | 2,771 → 2,562 | 5,626 → 2,693 | 2,727 → 2,321 |
| Open the long conversation | 2,954 → 2,785 | 5,973 → 3,591 | 2,891 → 2,732 |
| Back to the board | 1,135 → 521 | 6,642 → 895 | 1,239 → 695 |
| Open Chat | 1,450 → 1,002 | 3,441 → 1,996 | 1,401 → 1,145 |
| Close Chat | 541 → 382 | 1,151 → 703 | 483 → 409 |
| Open Settings | 506 → 504 | 979 → 671 | 553 → 503 |
| Settings back to the board | 509 → 504 | 749 → 509 | 507 → 506 |
| New Task | 2,344 → 1,968 | 6,689 → 2,525 | 10,969 → 10,636 |
| Open Done archive | 549 → 532 | 4,610 → 1,521 | 746 → 612 |
| Cold start, first board paint | 2,001 → 1,236 | 4,360 → 3,928 | 2,578 → 1,615 |

New Task's first composer paint was 1,017 → 677 ms on the guest and 826 / 1,398 ms on updated Docker small / large. The harness now reports composer paint separately from settling and samples the long conversation once per requested run. A three-run guest probe at the same resolution reproduced the long New Task settling time with cursor blinking enabled. Disabling GTK cursor blinking only inside the measured app reduced the median settling time from 10,663 to 2,105 ms and the median frame count from 632 to 12. The composer appeared in 706 and 876 ms respectively. The late paints were an effect of the GNOME/GTK caret settings.

A coordinated main-thread profile of repeatedly opening a task on the large fixture collected 136 busy samples before the icon-cache change. About 78% included `PHGtkAssetIcon.updateGtkWidget` and `gdk_pixbuf_new_from_file_at_scale`. The decoder could be sampled repeatedly during one file load, so this measures the stack's presence in that capture. GTK shares decoded, bounded image variants by path, dimensions and tint, and skips native updates when the same variant is already displayed. At this stage the first decode of each variant still ran on the main thread. This applies to the board's logo, composer, repository controls, Skills and MCP screens. In a shorter profile of the cached build, the decode path occurred in one of 50 samples. Of the 47 busy samples, 20 were classified as SwiftCrossUI layout and 18 as view updates and node creation.

At this stage the target probes placed the first task conversation content at 353 ms on Docker small, 639 ms on Docker large and 440 ms on the guest. The board was visible again at 500, 895 and 459 ms respectively. On the large board, the app computed about 20,269 layouts going Back and 160,220 opening a short conversation. Two separate probes isolated the workspace watcher's revision state and added an outer board reuse boundary. Neither consistently reduced switch times, so the measured build omits them.

### Viewport rows and conversation open

- **GTK stack behavior (b, d).** Board columns and the Done archive use keyed vertical `AtomStack` rows inside an `AtomScroll`. On macOS the lazy stack uses SwiftUI's `LazyVStack`. GTK's stack either ignored the lazy property or built an unbounded slice because its stack measured without the visible height of its enclosing scroller. The atom now forwards the lazy property for keyed vertical rows. The fork uses the scroller's viewport and a small buffer to realize rows, and maintains widget order as rows enter and leave the viewport. This also reduces the first layout of the Raw Input list. Mixed content and scrolls with explicit row anchors keep their existing layout.
- **Conversation state invalidation (d).** On opening a task, SwiftCrossUI dirtied the root for a slash-command catalog result, for the internal scroll bookkeeping of an already-revealed question, and for an initial goal timestamp even if there was no goal. A GTK dump counted 14,956 layouts for one slash-catalog write. The composer reads the catalog when it needs to show commands, the scroll controller compares the previous question ID, and the first timestamp is assigned only for a task with a goal. Both Claude and Codex use the same composer and transcript state.
- **Empty repository selection.** New Task uses the shared repository validation path even when no repositories are selected. Returning for an empty selection saves the board read, measured at about 20 ms in the large Docker fixture. The same manager serves both app builds and the CLI.

The results below compare the two builds in this task. Each column shows three-run medians in milliseconds with the same fixture sizes and graphics setup as above. Switch rows time through the last painted frame, except where marked first paint. The Docker runs finished without timeouts or GTK warnings. One GNOME Back press received no layout update and timed out. All three Back presses in a dedicated rerun finished, and the table uses that rerun's median. The guest GTK log also reported missing `adw-gtk3` theme assets.

| Scenario | Docker small | Docker large | GNOME guest small |
| --- | ---: | ---: | ---: |
| Open a task | 2,562 → 2,008 | 2,693 → 1,940 | 2,321 → 1,931 |
| Open the long conversation | 2,785 → 2,471 | 3,591 → 2,279 | 2,732 → 2,665 |
| Back to the board | 521 → 516 | 895 → 568 | 695 → 621 |
| Open Chat | 1,002 → 664 | 1,996 → 699 | 1,145 → 660 |
| Close Chat | 382 → 355 | 703 → 430 | 409 → 383 |
| Open Settings | 504 → 508 | 671 → 507 | 503 → 506 |
| Settings back to the board | 504 → 510 | 509 → 506 | 506 → 506 |
| New Task | 1,968 → 1,289 | 2,525 → 1,473 | 10,636 → 10,624 |
| New Task, first composer paint | 826 → 612 | 1,398 → 820 | 677 → 654 |
| Open Done archive | 532 → 530 | 1,521 → 551 | 612 → 530 |
| Cold start, first board paint | 1,236 → 1,205 | 3,928 → 1,964 | 1,615 → 1,432 |

The 150 ms switch and 1 s cold-start budgets remain open. On large Docker the first target paint for a short conversation was 355 ms, and the switch still ran about 160,000 layouts before settling. The same run put the first Done archive paint at 231 ms and first Back target paint at 565 ms. The direct-click guest Settings probe isolated a tooltip paint from the existing pre-hover benchmark (environment class e). It measured a 114 ms first board frame on returning from Settings and 320 ms to settle.

### Conversation state and atom frames

- **Conversation state invalidation (d).** The task conversation composes the transcript and composer from shared atoms. SwiftUI tracks which bodies read each value. SwiftCrossUI's root was also observing the mention catalog, prompt suggestion, watcher storage and rendered transcript bounds. A GTK trace counted roughly 16,000 layouts for the mention catalog, 27,000 for a suggestion and 19,000–20,000 for each update to the rendered transcript window. The composer and its suggestion chip now own their state, the transcript owns its presentation bounds, and watcher lifetime follows the task without invalidating the view. The standalone Chat pane uses these same views.
- **Archive presentation (d).** The shared board previously asked its root to lay out the Done archive shell and then asked it to lay out the rows when the first page was assigned. The archive overlay now owns presentation and reads its bounded first page before showing the panel. Search, paging and row actions use the same task store and ordering.
- **GTK atom frame (d).** SwiftUI applies accessibility and debug drawing as modifiers to the atoms. GTK was adding an accessibility wrapper and an overlay graph for each atom even with Debug highlighting off. The existing GTK atom frame now applies accessibility to its child and creates the debug drawing only while highlighting is enabled. These changes also apply to composing, task cards, Settings and plugin atom views.

This run compared the preceding viewport snapshot with the state and frame changes before the archive panel was attached back to the board to restore macOS hit testing. Values are three-run medians in milliseconds. Switch timings use the last frame except where marked. Docker and GNOME ran on the same host as test and build jobs, which overlap the benchmark. Use the layout counters alongside wall-clock time.

| Scenario | Docker small | Docker large | GNOME guest small |
| --- | ---: | ---: | ---: |
| Open a task | 2,008 → 1,844 | 1,940 → 2,319 | 1,931 → 2,088 |
| Open the long conversation | 2,471 → 1,640 | 2,279 → 2,010 | 2,665 → 2,328 |
| Back to the board | 516 → 506 | 568 → 506 | 621 → 531 |
| Open Chat | 664 → 769 | 699 → 764 | 660 → 848 |
| Close Chat | 355 → 344 | 430 → 456 | 383 → 350 |
| Open Settings | 508 → 505 | 507 → 505 | 506 → 504 |
| Settings back to the board | 510 → 504 | 506 → 507 | 506 → 505 |
| New Task | 1,289 → 1,135 | 1,473 → 1,481 | 10,624 → 10,563 |
| New Task, first composer paint | 612 → 597 | 820 → 860 | 654 → 621 |
| Open Done archive | 530 → 514 | 551 → 573 | 530 → 341 |
| Cold start, first board paint | 1,205 → 1,182 | 1,964 → 2,161 | 1,432 → 1,850 |

On Docker large, opening a short conversation fell from about 160,000 to 87,000 layouts and the long conversation fell from 224,000 to 115,000. The Done panel's first frame was 85 ms on Docker small and 116 ms on GNOME. The median last frame was 514 ms and 341 ms, respectively. The large Done panel still took 554 ms to paint. No benchmark timed out. Docker reported zero GTK warnings. GNOME reported theme and GTK settings warnings and continued repainting the focused New Task composer after its first frame.

For Settings Back, the small Docker frame log shows a second unmap of the same tooltip window followed by a frame with zero SwiftCrossUI layout work. In a separate direct-click control that did not dwell on the buttons first, Settings Back settled in 157 ms on Docker small and 144 ms on Docker large. The standard pre-hover measurements remain in the table.

### Done archive drawer

The board is the base of the shared SidePanel. On macOS this keeps SwiftUI's native accessibility hit-test anchor beneath the board, so both the board and the archive rows receive clicks. On GTK, reading archive visibility in the modifier that wraps the board dirtied that wrapper as the drawer opened (class d). The atom now reads the visibility inside its drawer, and archive search runs inside the visible panel. Plugin SidePanels still take their visibility from their existing props.

The matching Docker comparison opened the actual archive button without hovering long enough to show a tooltip, and timed the first rendered task row and the last frame. Both snapshots mapped the same two row widgets on the small fixture and 16 on the large fixture. Values are medians of three runs.

| Done archive | Docker small | Docker large |
| --- | ---: | ---: |
| First task row painted | 198 → 141 ms | 496 → 467 ms |
| Last frame | 216 → 169 ms | 523 → 486 ms |
| SwiftCrossUI layouts | 7,875 → 2,655 | 22,427 → 17,193 |

The standard pre-hover run still recorded a median last frame of 535 ms on small Docker and 536 ms on large Docker with the scoped drawer. On the small GNOME fixture, the panel's first paint went from 166 to 101 ms and the last frame from 396 to 319 ms, with 7,875 → 2,655 layouts. The first actual row on large Docker and the last frames remain above the 150 ms target.

### History readiness and Chat animation

- **History readiness (d).** The shared conversation uses the transcript and composer atoms to show the startup loader and gate the composer. A SwiftCrossUI trace counted about 9,400 layouts each when the conversation cleared pending page jumps and marked the first history page loaded. The existing history presentation state now publishes readiness where the loader and composer read it. The page-jump counter is used only to discard stale requests, so its changes do not trigger presentation updates. This also applies to standalone Chat and its page navigation.
- **Animation clock (c).** The shared board's Chat transition requests 220 ms. SwiftCrossUI was advancing its clock by at most 33 ms per rendered frame, so a delayed GTK frame stretched the transition. The fork now uses monotonic elapsed time from the first frame, preserving the curve and final value. The same clock drives the other GTK size, position and opacity transitions. macOS continues to use SwiftUI's animation driver.

The separate large Docker history comparison counted 87,926 → 70,582 layouts for short conversation open and 119,029 → 105,549 for long conversation open. Short open settled in 2,683 → 1,793 ms and long open in 2,252 → 2,886 ms with builds and tests sharing the host.

| Chat animation measurement | Docker large | GNOME guest small |
| --- | ---: | ---: |
| Open Chat, last frame | 628 → 576 ms | 969 → 781 ms |
| Close Chat, last frame | 380 → 358 ms | 418 → 385 ms |
| Open Chat, first to last animation tick | 441 → 248 ms | 344 → 231 ms |

These are three-run medians with identical fixture sizes in each comparison. The desktop still has GTK theme warnings. Cold-start attribution in a separate Docker run measured 4–42 ms registering bundled fonts and 2–12 ms opening the store. Most time after readiness went into laying out and painting the board.

The combined snapshot with the scoped archive and history changes and SwiftCrossUI revision `efcb373` was measured again with three runs in Docker and on the GNOME guest. The table gives the epic sign-off baseline and the combined snapshot in milliseconds. Switches use the last frame, and cold start uses first board paint. Build and verification processes shared the host during these runs.

| Scenario | Docker small | Docker large | GNOME guest small |
| --- | ---: | ---: | ---: |
| Open a task | 2,771 → 2,302 | 5,626 → 2,232 | 2,449 → 2,057 |
| Open the long conversation | 2,954 → 2,634 | 5,973 → 1,900 | 2,873 → 2,110 |
| Back to the board | 1,135 → 509 | 6,642 → 800 | 1,765 → 617 |
| Open Chat | 1,450 → 1,130 | 3,441 → 1,350 | 1,394 → 1,027 |
| Close Chat | 541 → 445 | 1,151 → 493 | 550 → 372 |
| Open Settings | 506 → 508 | 979 → 600 | 585 → 505 |
| Settings back to the board | 509 → 509 | 749 → 510 | 508 → 504 |
| Open Done archive | 549 → 528 | 4,610 → 531 | 863 → 391 |
| Cold start, first board paint | 2,001 → 1,834 | 4,360 → 2,831 | 2,162 → 2,119 |

The New Task composer first painted in 1,113 ms on small Docker, 1,150 ms on large Docker and 670 ms on GNOME. The GNOME window kept repainting while the composer was focused, extending its median last frame to 10,621 ms. No scenario timed out. Docker recorded zero GTK warnings, and GNOME recorded 51 theme and settings warnings. The large Docker fixture did roughly 63,100 layouts for a short open and 101,400 for the long open.

### Commit-time layout and lazy scrolling

The shared stack and frame atoms use SwiftUI layout on macOS and SwiftCrossUI layout on GTK. In SwiftCrossUI, a stack can redistribute space during commit. That pass previously lost the layout version of the view supplying the children, so the children could treat the same inputs as new (class d). SwiftCrossUI now uses the same version for planning and committing the layout. This also reduces work in the composer, task sidebar, and plugin panels.

The GTK lazy stacks now account for their own vertical origin before their first native allocation. Once allocated, they calculate the visible range from the scroll adjustment and their position within its content. A scroll refreshes the mounted rows when the viewport approaches their edge. This fixed a clipped Done row caused by reading the previous frame's position. A matched 150-task wheel-and-open check preserved every pixel in the board and archive captures, including the partial archive row at the bottom. On the same board, collapsing a tall epic with the header already in view made the ungrouped Backlog cards appear and open without scrolling. The scroll observer still only receives notifications when the GTK adjustment changes, so pure geometry changes remain a point to check when adding layouts around lazy lists. Raw Input and the other GTK lazy lists use the same renderer.

These are three-run medians for SwiftCrossUI `6b0fee0` compared with the preceding `efcb373` build. Switches use the last frame except for the separately marked first paints. Build and test processes shared the Docker host during measurement.

| Scenario | Docker small | Docker large | GNOME guest small | GNOME guest large |
| --- | ---: | ---: | ---: | ---: |
| Open a task | 2,302 → 1,819 ms | 2,232 → 1,766 ms | 2,057 → 2,033 ms | 1,927 → 1,931 ms |
| Open the long conversation | 2,634 → 1,534 ms | 1,900 → 1,349 ms | 2,110 → 1,890 ms | 2,386 → 1,746 ms |
| Back to the board | 509 → 510 ms | 800 → 507 ms | 617 → 584 ms | 752 → 749 ms |
| Open Chat | 1,130 → 621 ms | 1,350 → 583 ms | 1,027 → 709 ms | 778 → 748 ms |
| Close Chat | 445 → 334 ms | 493 → 358 ms | 372 → 377 ms | 392 → 395 ms |
| Open Settings | 508 → 504 ms | 600 → 505 ms | 505 → 503 ms | 516 → 506 ms |
| Settings back to the board | 509 → 505 ms | 510 → 504 ms | 504 → 505 ms | 506 → 506 ms |
| New Task, first composer paint | 1,113 → 637 ms | 1,150 → 682 ms | 670 → 786 ms | 678 → 633 ms |
| New Task, last frame | 1,757 → 981 ms | 1,766 → 1,157 ms | 10,621 → 10,711 ms | 10,648 → 10,602 ms |
| Open Done archive | 528 → 519 ms | 531 → 525 ms | 391 → 364 ms | 634 → 714 ms |
| Open Done archive, first panel paint | 123 → 105 ms | 510 → 519 ms | 158 → 129 ms | 408 → 492 ms |
| Cold start, first board paint | 1,834 → 1,368 ms | 2,831 → 1,723 ms | 2,119 → 1,866 ms | 2,346 → 2,322 ms |

All measured switches still miss the 150 ms last-frame budget. Cold board paint still misses 1 s. The focused New Task composer continued to repaint on GNOME. All runs completed without timeouts. Docker emitted zero GTK warnings and GNOME emitted the same 51 theme and settings warnings as the preceding run.

### Timing attribution for the remaining switches

- On the large Docker board, the conversation had already sent its history request 33 ms before the first shell frame in one traced open. After the history was ready, that open performed another 25,452 layouts and took 876 ms to paint the transcript. This includes rendering the loaded messages and updates from the surrounding conversation state.
- Tracing the shared Page atom on the large Docker fixture found one substantial final size proposal per warm switch. Its first conversation layout did 7,461 computations and took 560 ms. Later opens made the same number of computations in 135–144 ms. On Back, the retained board's Page layout used another 4,796–5,824 computations in 38–56 ms, within a switch that also disposed of the previous conversation and updated the surrounding views.
- On the same board, startup waited 304–376 ms for the first board sidebar reads. The saved usage read took 72–123 ms from the app and 5–21 ms inside the daemon. The first board frame includes the Scheduled Tasks entry and saved Agents info.
- In the three large Docker New Task runs, the existing create diagnostics recorded 140–230 ms for the save. The lock timing includes dispatching the lock acquisition to a background task and waiting to resume the save on the main actor.
- With the standard hover before a Settings Back click, the small Docker board painted in 61–103 ms in a separate three-run probe. The last frame still came about 504 ms after the click. GTK drops the already hidden tooltip surface when its 500 ms browse timer expires. The standard frame log records the second surface unmap and a parent repaint with zero SwiftCrossUI layouts. Releasing the native surface on the original dismissal moved the second unmap forward. The parent still painted again about 503 ms after the click. [GTK tooltip lifetime](https://raw.githubusercontent.com/GNOME/gtk/gtk-4-22/gtk/gtktooltip.c)
- In a separate three-run large Docker probe, clicking Settings Back without a hover dwell settled in a median of 136 ms. The same direct-click probe put task Back at 428 ms and Done at 535 ms. The standard pre-hover measurements remain the switch budget reference.

- With the same optimized app, disabling native GTK animations only in an isolated small Docker fixture reduced the short conversation from 1,774 to 1,072 ms settled and from 47 to 9 frames. Both runs used 55,044 median layouts. GTK starts an overlay indicator fade on adjustment changes, including when Playhouse sets the initial transcript position. The macOS scroll shim moves the clip view without requesting an indicator flash. A scoped GTK indicator probe cut the Docker short conversation’s median frame count from 44 to 9, while the median settled time changed from 1,524 to 1,515 ms. On GNOME, it changed from 1,572 to 1,564 ms. The app keeps native animations enabled. [GTK 4.22 scrolled window source](https://raw.githubusercontent.com/GNOME/gtk/gtk-4-22/gtk/gtkscrolledwindow.c)

### Generated tuple view names

SwiftCrossUI uses a widget's view name for inspection and snapshots. For generated tuple views it previously formatted the full Swift generic type, then stripped the generic arguments. This work appeared on 10 of 69 busy samples in an exploratory GTK navigation profile. The fork now gives each generated tuple type its existing short name directly (class d). Widget inspection and snapshot matching use the same names on the board, conversation, archive, Chat, and settings.

Three-run medians below compare 6b0fee0 with eb04e53 in each environment. The benchmark ran only cold start and conversation navigation for this comparison. Every input reached its target.

| Scenario | Docker large, before → after | GNOME small, before → after |
| --- | ---: | ---: |
| Cold start: first painted board | 1,451.8 → 1,391.3 ms | 1,496.7 → 1,355.6 ms |
| Open a short conversation, settled | 1,589.9 → 1,631.3 ms | 1,708.6 → 1,535.7 ms |
| Open the long conversation, settled | 1,295.6 → 1,258.5 ms | 1,624.2 → 1,617.5 ms |
| Back to the board, settled | 504.4 → 535.7 ms | 556.7 → 546.7 ms |

Warm switch results varied. The cold change includes variation in startup time before the first board layout. Scrolled board and archive screenshots matched byte for byte on the same Docker fixture.

### Full switch run with the tuple-name change

Three runs per size with the same optimized GTK source and eb04e53. Times are medians in milliseconds. The switch rows use the last paint, except for the separate first-paint measurements. All inputs reached their targets. Docker produced zero GTK warnings and GNOME produced 51 theme and settings warnings per size. Docker ran alongside the focused GTK tests and an experimental build.

| Scenario | Docker 16 | Docker 150 | GNOME 16 | GNOME 150 |
| --- | ---: | ---: | ---: | ---: |
| Cold start first board paint | 1,051 | 1,485 | 1,454 | 1,675 |
| Open a short conversation | 1,563 | 1,823 | 1,713 | 1,580 |
| Open the long conversation | 1,103 | 1,566 | 1,515 | 1,707 |
| Back to the board | 506 | 507 | 542 | 667 |
| Open Chat | 503 | 567 | 740 | 750 |
| Close Chat | 314 | 334 | 361 | 359 |
| Open Settings | 503 | 503 | 505 | 504 |
| Back from Settings | 503 | 503 | 504 | 506 |
| New Task first composer paint | 494 | 627 | 433 | 516 |
| New Task settled | 824 | 982 | 10,410 | 10,491 |
| Open the Done archive | 511 | 518 | 314 | 564 |

GNOME's New Task settled time includes the caret activity described above. On the small GNOME fixture the target first painted at 89 ms for Done, 92 ms for Settings Back, and 139 ms for Close Chat. Their last paints still exceeded the settled budget. The complete run remains above both the cold start and switch targets.

### New Task button scope

The board owned the New Task button's disabled state. On GTK, changing that state could lay out the board as the save started. One traced pass took 179 ms and 14,841 layout computations. The button now observes the save state in its own view. The existing task creation and persistence flow still decides when to open the conversation. The pending ID continues to filter the task out of the board while the store publishes it. A column that filters the pending row observes completion and can show the retained task on Back. Scheduled Tasks and the shortcut use the same creation guard.

Five New Task runs per build on the 150-task fixture, with the same GTK renderer and fork pin:

| Metric | Docker, before → after | GNOME, before → after |
| --- | ---: | ---: |
| First paint after clicking New Task | 163.2 → 27.2 ms | 173.1 → 42.4 ms |
| First composer paint | 651.7 → 562.2 ms | 650.4 → 549.8 ms |
| Last paint | 1,021.7 → 920.7 ms | 10,621.5 → 10,531.1 ms |
| SwiftCrossUI layout computations | 83,133 → 67,013 | 79,391 → 63,744 |

The first paint shows button feedback. The first composer paint still exceeds 150 ms. The GNOME last-paint measurements include caret activity. A separate three-run Docker check of the final state model kept first feedback at 40 ms for 16 tasks and 32 ms for 150 tasks. The composer first painted at 723 and 869 ms while that run shared CPU with builds and tests. In the matching GNOME run, first feedback was 38 ms for 16 tasks and 44 ms for 150 tasks. The composer first painted at 430 and 569 ms.

### Completed startup reads

The first board waits for its sidebar's plugin registry and saved Agents info. On the small Docker fixture, the saved usage request had finished by the time the plugin registry finished its menu-session read. The launch barrier still queued a main-actor waiter for the completed usage request. The registry now records completion, and the usage model returns when its report is already available. The first frame still includes Scheduled Tasks and the saved usage.

Five matched launches per build and size gave these medians in milliseconds:

| Metric | Docker 16 | Docker 150 | GNOME 16 | GNOME 150 |
| --- | ---: | ---: | ---: | ---: |
| Sidebar ready | 541 → 457 | 559 → 468 | 854 → 735 | 802 → 727 |
| First board paint | 1,107 → 1,003 | 1,493 → 1,550 | 1,482 → 1,293 | 1,822 → 1,731 |

The earlier readiness held across sizes. First board paint also depends on the subsequent GTK construction pass. The 150-task Docker timings varied during construction while the host shared a Swift build and GTK test run.

### Adaptive Linux GTK scheduling

SwiftCrossUI's GTK event loop drove Foundation's main run loop with a timer that could wait 50 ms between passes. Small, sequential async operations could each wait for that timer. A fixed 5 ms probe lowered the small Docker cold board median from 1,115 to 848 ms and GNOME short-conversation settling from 1,595 to 957 ms. It raised GNOME median idle app CPU to 1.83% on the board and 2.25% in a conversation.

The GTK fork now starts at 5 ms and uses that interval briefly after servicing a Swift run-loop source. It returns to a maximum 50 ms interval at rest and checks for an earlier Foundation timer. Both GTK environments run the same scheduler. The macOS native event loop is unaffected. [Foundation run-loop dispatch](https://github.com/swiftlang/swift-corelibs-foundation/blob/main/Sources/CoreFoundation/CFRunLoop.c)

Three matched runs per build compared eb04e53 with 3cc1a7e using the same app source and fixture in each environment. The following are medians in milliseconds, except for idle app CPU:

| Scenario | Docker 16 | Docker 150 | GNOME 16 |
| --- | ---: | ---: | ---: |
| Cold start first board paint | 1,051 → 773 | 1,577 → 1,366 | 1,347 → 1,187 |
| Open a short conversation, settled | 1,607 → 768 | 1,739 → 838 | 1,598 → 1,447 |
| Open the long conversation, settled | 1,344 → 912 | 1,213 → 1,504 | 1,803 → 1,263 |
| Back to the board, settled | 504 → 506 | 508 → 507 | 507 → 518 |
| Open Chat, settled | 504 → 506 | 546 → 532 | 784 → 597 |
| New Task first composer paint | 403 → 388 | 550 → 527 | 406 → 448 |
| Idle app CPU on the board | 0.2% → 0.2% | 0.2% → 0.2% | 0.50% → 0.50% |
| Idle app CPU in a conversation | 0.5% → 0.4% | 0.2% → 0.2% | 0.75% → 1.00% |

The GNOME control missed its first Back press before the button action ran. Its Back median uses the two successful presses. The candidate completed all three. The large Docker fixture's long conversation was slower in this comparison while the short conversation improved. This result does not establish the 150 ms switch budget.

### Combined build

The combined optimized GTK snapshot includes the New Task state scope, completed startup reads, and the adaptive timer. Docker and the GNOME guest ran the same binary. Each number is the median of three runs in milliseconds. Switch times are settled except where the row specifies first paint.

| Scenario | Docker 16 | Docker 150 | GNOME 16 | GNOME 150 |
| --- | ---: | ---: | ---: | ---: |
| Cold start first board paint | 818 | 1,349 | 1,465 | 1,752 |
| Open a short conversation | 1,027 | 902 | 1,051 | 1,628 |
| Open the long conversation | 1,291 | 1,273 | 1,239 | 1,583 |
| Back to the board | 509 | 506 | 509 | 621 |
| Open Chat | 503 | 837 | 554 | 867 |
| Close Chat | 332 | 344 | 372 | 389 |
| Open Settings | 502 | 504 | 504 | 504 |
| Settings back to the board | 503 | 506 | 505 | 504 |
| New Task first composer paint | 480 | 564 | 514 | 686 |
| New Task settled | 790 | 902 | 10,464 | 10,648 |
| Open the Done archive | 521 | 538 | 349 | 615 |

The 16-task Docker board painted within 1 s in all three launches. The 150-task Docker board and both GNOME boards exceeded 1 s. No switch met 150 ms settled. The small Docker archive first painted at 97 ms, and the small GNOME archive first painted at 112 ms. The settled times include the transition and later native frames.

The GNOME 150-task Back median uses the two successful presses. The first press timed out with no layout work and no board transition. A subsequent press during setup for the next scenario returned to the board. The GNOME New Task measurements include caret blinking. Docker completed every switch with no timeouts or GTK warnings.

Each screen-switch trial measures one press and waits for a top-level paint after the target map or unmap in the frame log. The benchmark keeps timed-out measurements in the raw results. The summary uses completed measurements for its median and p90 and flags a scenario that timed out as failing its budget.

In a separate three-run check per GNOME size, a process-local GTK setting disabled caret blinking on focus. New Task settled in 724 ms on the 16-task board and 958 ms on the 150-task board. The composer first painted at 387 ms and 600 ms. The default desktop run is the basis for the table.

### Bundled asset decoding on GTK

One later cold run on the 150-task GNOME fixture stopped during board construction. Its main-thread stack was blocked in Glycin through GdkPixbuf, called from `PHGtkAssetIcon.updateGtkWidget` while SwiftCrossUI measured the board. The shared `BoardBranding` view uses `AtomIcon` on both platforms. That atom uses SwiftUI's asset image on macOS and the GTK asset shim on Linux. The synchronous GTK decode and the guest's GdkPixbuf loader account for the split (d, e).

The GTK shim reserves the requested icon size and decodes on a background worker. It limits concurrent decodes to three and shares cached or pending variants by file, dimensions and tint. Only the current request updates a live widget. This covers the logo, tinted composer icons, repository controls, Skills and MCP screens, and plugin asset icons.

The GTK launch regression copies the actual app bundle for the case and withholds the original bundled PNG bytes through a pipe. The previous build stops before the board paints while the decoder waits. The async build paints the board, then renders the original logo when the bytes arrive. The regression checks the visible pixels before restoring the normal file. Settled Docker captures of the logo, the tinted Goal icon and the conversation matched byte for byte.

The bounded decoder build completed three runs per fixture size in both environments. The same optimized Linux executable ran on Docker and GNOME. The 16-task GNOME fixture was reseeded after archiving retired test sessions from the guest's temporary filesystem.

| Scenario | Docker 16 | Docker 150 | GNOME 16 | GNOME 150 |
| --- | ---: | ---: | ---: | ---: |
| Cold start first board paint | 904 | 1,288 | 1,187 | 1,569 |
| Open a short conversation | 1,940 | 1,572 | 1,473 | 2,113 |
| Open the long conversation | 1,101 | 1,128 | 1,201 | 1,364 |
| Back to the board | 985 | 506 | 509 | 667 |
| Open Chat | 554 | 520 | 573 | 853 |
| Close Chat | 326 | 355 | 346 | 422 |
| Open Settings | 503 | 504 | 505 | 516 |
| Settings back to the board | 505 | 504 | 505 | 509 |
| New Task first composer paint | 443 | 541 | 316 | 751 |
| New Task settled | 755 | 912 | 10,288 | 10,715 |
| Open the Done archive | 520 | 525 | 338 | 770 |

Times are medians in milliseconds. All recorded runs reached their target. The Docker 16-task cold median is below 1 s, and the other cold medians exceed 1 s. Every settled switch still exceeds 150 ms. Two small Docker short opens had 49 painted frames each during this build and test cohort, compared with seven frames in the other run. GNOME New Task still includes desktop caret blinking.

### First target paint

Use 150 ms as the responsiveness goal and retain the shared transitions.
These are the first main-window paints after the target marker appeared or
disappeared, in ms, from the same three-run cohorts above with normal pointer
hover. Keep settlement alongside this measure to catch expensive later frames.

| Target | Docker 16 | Docker 150 | GNOME 16 | GNOME 150 |
| --- | ---: | ---: | ---: | ---: |
| Short conversation Back button | 349 | 283 | 218 | 522 |
| Long conversation Back button | 270 | 281 | 217 | 343 |
| Back button disappears | 267 | 394 | 252 | 441 |
| Chat opens | 307 | 262 | 213 | 359 |
| Chat closes | 114 | 177 | 135 | 265 |
| Settings opens | 243 | 275 | 217 | 398 |
| Settings closes | 89 | 125 | 101 | 169 |
| New Task composer | 443 | 541 | 316 | 751 |
| Done panel | 112 | 402 | 117 | 553 |

Seven of 36 medians reach 150 ms. The marker is a proxy for responsiveness.
In particular, the Back button can appear before history is readable, and
its disappearance does not prove the board can handle another click.
New Task has the slowest target paint in all four cohorts, even before
caret blinking affects settlement. Prioritize construction up to the first
composer frame when evaluating future changes.

Three additional interleaved pairs on GNOME with 16 tasks compared the
default allocator with jemalloc preloaded for the benchmark process tree.
Median cold board paint went from 1,318 to 1,246 ms, short conversation
from 529 to 508 ms, long conversation from 238 to 192 ms and Done from
137 to 164 ms. Back timed out once in the control and twice with jemalloc.
The small sample and missed presses make this unsuitable for choosing a
new runtime dependency. The app retains its default allocator.

### Direct click and native tooltip comparison

Three interleaved pairs on the same 150-task Docker build compared the standard pre-hover with a click made immediately after moving the pointer to the control. Every press reached its target. Times are medians in milliseconds.

| Switch | Pre-hover target paint | Pre-hover settled | Direct target paint | Direct settled |
| --- | ---: | ---: | ---: | ---: |
| Back from a task | 344 | 507 | 318 | 318 |
| Back from Settings | 107 | 504 | 93 | 93 |
| Open the Done archive | 319 | 528 | 319 | 524 |

Settings Back completed within 150 ms on all three direct-click trials. The standard pre-hover remains the acceptance measurement. Opening Done stays above budget even when the click follows the pointer move immediately.

The Done click handler, including fetching the first archive page, took 4 ms in a traced large run. In a direct-click trace the first panel paint accounted for 17,062 SwiftCrossUI layouts. Native frames continued for another 187 ms with no additional layout calculations.

Two renderer probes used three fresh large Docker fixtures per variant. Making expanded epic task rows lazy reduced median first board paint from 1,210 to 850 ms. The first Backlog wheel gesture rose from 12,619 to 28,576 layouts and its main-loop stall from 117 to 342 ms. Stopping the widget-name parser at its first generic delimiter reduced median short-conversation target paint from 530 to 448 ms, while cold board paint moved from 1,064 to 1,167 ms and first Back paint from 317 to 388 ms. Both probes stayed out of the build.

A third large Docker probe let GTK's Foundation timer service consecutive ready sources for up to 2 ms per tick. Three matched runs moved the median New Task composer paint from 495 to 512 ms and short conversation settlement from 1,250 to 1,838 ms. Median idle board CPU stayed at 0.6%. The measured build retains the single-source adaptive timer.

The GTK replacing Page normally releases the outgoing conversation while Back lays out the retained board. Delaying the whole release until after the board painted moved the direct-click Back median first target from 344 to 239 ms and its last frame from 344 to 331 ms. Holding only the detached native widgets, with SwiftCrossUI state released immediately, moved the Back median from 295 to 333 ms in a separate matched cohort. Both used three large Docker fixtures per variant. The measured build uses the original immediate release.

Three interleaved large Docker trials per variant measured SwiftCrossUI's observation setup. Allocating the observation lifetime only on demand moved first board paint from 1,275 to 1,092 ms, while short conversation settlement moved from 1,147 to 1,348 ms. Caching the set of fields that may hold observable properties moved first board paint to 1,084 ms and short conversation settlement to 1,216 ms. Neither variant changed the first conversation paint by more than 45 ms at the median. These were prototype builds.

A matching GNOME check of the on-demand lifetime on the 16-task board moved median first board paint from 1,177 to 1,065 ms and short-conversation settlement from 1,838 to 1,845 ms. We recorded one missed Back press in each of the three-run groups. The measured build retains the existing observation setup.

A Docker prototype reused final measurements for repeated size proposals even before the subtree had committed, then laid out the selected proposal again at commit when needed. Two direct-click trials per build on the 150-task fixture showed no consistent win. Done computed 17,062 layouts in all four samples. Long conversation settlement took 965 and 968 ms in the control and 1,121 and 1,153 ms in the prototype. Back took 323 and 247 ms in the control and 310 and 296 ms in the prototype. We discarded this change. These trials test reuse within a layout pass and say little about avoiding invalidation between passes.

Chat uses a shared 220 ms transition and the Done drawer uses a shared 240 ms transition. A last-paint budget of 150 ms also includes those motion frames. First target paint and subsequent animation are reported separately above.

## Hotspots

Profiled on 2026-12-13 with `profile.sh large <scenario> --runs 8 --seconds 75` for open_conversation, settings, chat, card_menu, scroll_board and idle (428 busy main-thread samples pooled, the board's 1 Hz timers included). The scenarios all spend their time the same way, the whole board or conversation being rebuilt, so the pooled numbers rank the work. Each percentage is the share of busy samples with that frame on the stack.

1. **SwiftCrossUI rebuilds and lays out the whole tree on each change.** `ViewGraphNode.bottomUpUpdate` is on 31% of busy samples, `computeLayout` on 18%, `commit` on 12%, and `ErasedViewGraphNode.init` (building nodes again) on 14%. The layout counts in the frame log say the same: opening the Done archive on the large board computes about 820,000 layouts, and Back about 395,000. The work starts from an observed change (`Publisher.observeAsUIUpdater`) at the root, so a 1 Hz timer on one card relays out the board (24–300 layouts per tick on an idle board, 3% of a core on the large one). This is the bottleneck the `linux-ui-tests-remaining-bottleneck` note describes; the "Layout reuse" pitfall in `docs/linux-ui-porting.md` lists the tools (`.equatable()`, `PHReusedWhileUnchanged`).
2. **PlayhouseUI shims on every node**: `PHHitTestingView.commit` 8.4% and `computeLayout` 5.8%, `GTKIdealButtonLabel.computeLayout` 3.3%, `GtkPopoverModifier.computeLayout` 2.8%, `PHCollapseView` 1.4%. They are cheap one by one, but they're on every row, and the whole tree is visited.
3. **GTK re-measures and re-renders the whole window.** `gtk_custom_root_widget_measure` (SwiftCrossUI's root) 11.4% with `gtk_layout_manager_measure` 11.7%, allocate 7.9%, `gtk_widget_queue_resize` 7.0%. `gtk_fixed_move` and `gtk_fixed_layout_child_set_transform` are 6.5%, all from `GtkBackend.setPosition`, which a commit calls for every child even when it didn't move. `gsk_renderer_render` (cairo) is 14.5% and snapshots 7.5%.
4. **An X11 round trip per root resize**: `gdk_display_get_monitor_at_surface` with `gdk_x11_monitor_get_workarea` is 6.5%, from GTK's toplevel size computation, which runs each time a resize reaches the window: every SwiftCrossUI update queues one at the root.
5. **Popups**: a menu's X window maps within 20–300 ms, but its first frame waits for the board's relayout (1.1 s small, 5.3 s large), so it shows black until then. The menu waits on the same whole-tree work as item 1, not on popup setup.
6. **Memory grows without bound.** App RSS goes from 349 MB to about 1 GB after the small soak and from 673 MB to 4 GB after the large run, about 68 MB a minute while the soak navigates; the threads stay level (45–60). In an earlier run the OOM killer ended the app at 3.5 GB of anonymous memory while another build shared the Docker VM. The daemon stays at 75–105 MB.
7. **Sidebar polling**: `MonitorsSidebar`'s task and its `DaemonClient.call` are on 2.3% of busy samples, also when idle.
8. **GTK warnings**: 2,500–3,300 per run, nearly all `Trying to measure GtkPassthroughFixed … for width of N, but it needs at least N+1` (about 85%) and the same for `GtkLabel`: SwiftCrossUI proposes one pixel less than a widget's minimum, so GTK warns on each such layout.
9. **The accessibility bridge, for screen reader users**: while a client reads the accessibility tree (the first version of this harness did), GTK sends a D-Bus message for every change to what it read. That took about 45% of busy main-thread time in every scenario and made a keystroke five times slower (103 ms against 18 ms on the small board). A person with a screen reader pays this; with the whole-tree rebuilds of item 1 every layout pass becomes D-Bus traffic too.

