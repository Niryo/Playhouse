# Transcript responsiveness

Measure the task conversation and standalone sidebar independently. Use the
same mixed Markdown fixture at 20 and 200 turns, with a long code block and
table in view. Record hardware, OS, refresh rate, build configuration, viewport
and power mode. Start a fresh process for each cold run. Separate warm returns,
idle typing and typing during streaming. Report Debug separately from Release.

| Action | Measurement | Proposed budget per surface |
| --- | --- | --- |
| Enter | selection to first drawn populated history | p95 < 100 ms |
| Leave | back or close to drawn interactive board | p95 < 50 ms |
| Scroll | main thread work per frame in each direction, including paging | p95 < 16.67 ms at 60 Hz |
| Type | scheduled key to drawn updated composer, including queue delay | median < 16 ms, p95 < 32 ms, p99 < 50 ms |

Require zero routine stalls over 100 ms. Compare typing p95 at both lengths
and flag growth of 10% or more. Use at least 20 navigation samples and 200
keys per condition. Keep raw samples. Reject missing history, incomplete
scrolls, dropped input and silent streaming. Do not average surfaces together.

## Running the gate

Run on an idle Mac with a visible graphical session. The first command builds
Release. Run the following from the same worktree in Bash.

```bash
set -e
root=$(mktemp -d /tmp/playhouse-kpi.XXXXXX)
build=()
for surface in task chat; do
  for turns in 20 200; do
    PLAYHOUSE_TRANSCRIPT_BENCHMARK_ONLY="$surface" PLAYHOUSE_BENCHMARK_TURNS="$turns" \
    PLAYHOUSE_BENCHMARK_SCROLL=1 scripts/benchmark-transcript.sh "${build[@]}" \
      --runs 1 --out "$root/$surface-$turns"
    build=(--skip-build)
  done
done
python3 scripts/check-transcript-performance.py "$root"
```

Each process opens the real board in a separate benchmark profile. The runner
archives the store beside its JSON. Do not share the store. It may contain
local settings. If a run crashes, check for live benchmark processes and move
the directory reported by the runner aside only after verifying its ownership.

Opening starts at board selection for a task or toggling a seeded sidebar.
It includes first layout and history presentation. It excludes process startup,
fixture import and physical mouse delivery. The first open is a single sample
per fresh process. The warm series uses 20 cycles with 400 ms dwell each way.
Close measures the board returning after Back or sidebar dismissal, with focus
released from the editor and a drawn, hit-testable window. It does not measure
the time to complete another board operation.

The scroll probe targets the attached transcript scroll surface and records
synchronous work through display flush. Input samples include scheduling delay
from the intended event time through window key dispatch and display flush.
They exclude physical display scanout. Each condition uses 200 keys at 20 Hz.
The streaming probe feeds text deltas through the existing benchmark entry
point. Provider startup and network latency are outside the measurement. The
benchmark prevents App Nap during measurement. Product builds do not.

## Implementation references

[CodeMirror view state](https://github.com/codemirror/view/blob/main/src/viewstate.ts)
tracks visible lines and auxiliary viewports for selections. Test whether
scroll work grows with loaded history while visible content stays fixed.
[Streamdown](https://github.com/vercel/streamdown/blob/main/packages/streamdown/lib/streamdown.tsx)
splits Markdown into blocks and memoizes rendering. Measure splitting as well
as rendering. An unchanged block can still cost time if every delta scans the
full reply. Check open fences, reference links and tables against a full parse
before reusing rendered blocks.

## First measured gate, 2026-12-22

Apple M2 Pro, macOS 26.6.2, Release, 1300 × 900 points, 60 Hz simulated
scroll cadence. Actual display refresh and power mode were not captured.
All numbers below are milliseconds. Each row is one process, so cold open
is a single observation, not a percentile estimate. Other columns are p95.

| Surface | Turns | Cold | Reopen | Exit | Up | Down | Idle key | Streaming key |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Task | 20 | 274.09 | 57.17 | 68.24 | 11.08 | 5.15 | 15.42 | 7.57 |
| Task | 200 | 294.60 | 57.87 | 65.73 | 6.79 | 5.18 | 15.48 | 7.84 |
| Chat | 20 | 239.30 | 47.16 | 53.06 | 7.21 | 6.28 | 14.89 | 7.08 |
| Chat | 200 | 260.47 | 47.76 | 55.51 | 6.56 | 6.55 | 15.00 | 8.57 |

The gate failed for cold entry and exit on every row and for chat streaming
growth (+21%). The largest key delay was 54.79 ms and the largest scroll
frame was 63.47 ms. Tail frames still exceed a single refresh interval.

With PLAYHOUSE_BENCHMARK_REMOUNT=1 on the same build, 200-turn reopen p95
was 1350.30 ms for tasks and 1086.51 ms for chat. This isolates the value of
keeping a panel mounted for quick returns. It does not measure the original
checkout. Switching tasks or waiting beyond the ten-second retention period
still incurs construction work. This benchmark does not cover Debug builds,
real provider bursts, or a board populated with hundreds of other tasks.

## macOS follow-up, 2026-12-22

The initial window is already narrow. In loadConversation, history assignment
and selection of openingWindowStartID happen before the next suspension.
For this fixture that selects the latest exchange. Reducing the 40-message
fallback for conversations without a window would miss this path.

In a separate instrumented process, 73 of 86 main-thread samples under
TranscriptLayout also contained Swift metadata, type lookup, witness table
or conformance functions. Counting each stack once avoids double-counting
nested calls. These are inclusive counts across the capture. They do not
mean type lookup alone consumed 85% of cold entry.

A temporary Release build with OTHER_SWIFT_FLAGS extended by
`-Xfrontend -prespecialize-generic-metadata` missed the gate on the
200-turn task. Cold entry took 325.15 ms (302.00 ms main-thread CPU),
reopen p95 58.86 ms and exit p95 66.20 ms. Up/down frame work p95 was
5.93/5.63 ms, with a 205.72 ms worst downward frame. Idle and streaming
key p95 were 16.31 and 9.70 ms. One process cannot establish a regression,
but this run gives no reason to adopt the flag. Rebuild without the
temporary xcconfig before using --skip-build for baseline measurements.

The standard Release benchmark was rebuilt after the experiment. A navigation
run without scrolling measured 303.4 ms cold (277.2 ms main-thread CPU) and
64.41 ms exit p95. A five-second sample during repeated returns and reopens
captured 2,289 main-thread stacks. Of those, 1,988 included mach_msg or
semaphore waits, 237 AttributeGraph, 83 sizeThatFits, 77 DisplayList,
and only two TranscriptLayout. Categories overlap. This capture includes
focus and idle time and cannot attribute all of that work to Back alone.
It points toward reducing invalidation across the board and panel on
visibility changes before doing more Markdown work for warm navigation.

## macOS stack change, 2026-12-22

The macOS stack now constructs hover, shape, collapse, scroll identity and
text styling layers only when requested. The benchmark still uses the same
Release fixture, navigation actions and limits. Each cold value below is
one observation. All other columns are p95 in milliseconds.

| Surface | Turns | Cold | Reopen | Exit | Up | Down | Idle key | Streaming key |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Task | 20 | 261.52 | 58.15 | 69.17 | 6.27 | 5.72 | 15.70 | 8.29 |
| Task | 200 | 278.98 | 54.04 | 64.96 | 6.76 | 92.83 | 14.01 | 26.45 |
| Chat | 20 | 238.74 | 31.89 | 37.72 | 5.47 | 5.99 | 15.43 | 8.59 |
| Chat | 200 | 251.03 | 33.11 | 42.38 | 5.34 | 5.90 | 13.73 | 9.54 |

Chat exit passed at both lengths. Both surfaces missed cold entry and
streaming key growth. Task exit failed at both lengths. Long task streaming
p99 reached 74.83 ms and maximum 116.41 ms. Downward scrolling peaked at
985.36 ms. The Mac was running another E2E daemon and a VM when checked
after the suite. The one-minute load average was 31.84.

A repeat of the long task on the same binary had one-minute load averages
between 13.34 and 30.36. Downward p95 fell to 7.16 ms but the worst frame
still took 302.44 ms. Both traversals covered 307,395 points in 3,415 frames.
Wall time fell from 129.51 to 67.27 seconds while main-thread CPU fell from
25.05 to 18.92 seconds. This gap warrants measuring scheduling and display
waits separately. The repeat had cold entry 363.26 ms, main-thread CPU
254.20 ms, exit p95 56.95 ms and streaming key p95 10.88 ms. Neither run
passes. Host contention cannot explain away the cold CPU cost.

## Cold opening phase probe, macOS

Two fresh Release processes per combination. The first column of timings
measures the synchronous render immediately after selection. The second
measures elapsed time from selection to the history callback. The third
includes the final display flush. The columns overlap. All values are ms.

| Surface | Turns | First render | Callback | Populated frame |
| --- | ---: | ---: | ---: | ---: |
| Task | 20 | 20 / 38 | 239 / 258 | 261 / 280 |
| Task | 200 | 39 / 38 | 256 / 256 | 279 / 264 |
| Chat | 20 | 160 / 162 | 226 / 228 | 234 / 236 |
| Chat | 200 | 171 / 147 | 244 / 211 | 253 / 220 |

Selection and sidebar presentation schedule work differently. The first
synchronous render can finish before SwiftUI constructs the conversation.
The time to callback includes UI work and cannot be attributed to storage.
These temporary probes exited after opening and were deliberately rejected
by the full fixture validator because navigation and typing were absent.

Wrapping conversationBase and conversationWithTurnObservation in PHAnyView
gave 250–261 ms on three short task opens and 214 and 555 ms on chat.
The slower chat run consumed 288 ms main-thread CPU. Removed the experiment.
After rebuilding the regular benchmark, the short task took 313.4 ms
(306.2 ms CPU). Scroll up/down p95 was 6.1/13.4 ms with a 113.7 ms maximum
downward frame, which fails the stall budget.
