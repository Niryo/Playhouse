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

`run.sh` builds this worktree's optimized snapshot in its dev container (the `RELEASE=1` build of `scripts/linux/dev/common.sh`), then for each size starts an isolated session (its own data directory, X display, D-Bus and openbox, as `scripts/linux/dev/sandbox.sh` does), seeds it, runs `driver.py` and copies the results out. It writes `linux-<size>.json` (every run and the summary), the app's frame log and app log per size, and `results.json` and `results.md` (median and p90 per scenario against the budget) to `--out`, by default `/tmp/playhouse-linux-dev/<key>/perf-<time>`. The session stays in the container under `/tmp/phperf/<size>` until the next run, for `profile.sh`.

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
- **target**: the first frame after the scenario's target widget mapped (for example `conversation-scroll-view` when opening a conversation).
- **settled**: the last frame before the app went quiet (no frame and no stall for 0.5 s while the main loop kept beating). This is the number the budgets use for screen switches.
- **frames**, **layouts**, **stall_ms**: frames painted until settled, the layout computations in them, and the main-loop time spent in stalls.
- **gtk_layout_ms**, **paint_ms**: GTK's measure and allocate, and its snapshot and render, in those frames (in each run's record, not the summary table).
- **popup_first** and **popup_mapped**: for menus and popovers, the first frame drawn in the popup, and when its window appeared (black until that frame).
- **after_last_input**: for scrolling, the last frame after the last of 10 wheel notches sent over 200 ms.
- **lost_presses**: when a press shows nothing (no target screen or popup within 30 s), the driver presses once more, as a few Linux UI cases do, and counts it here. The baseline runs below lost none.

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

