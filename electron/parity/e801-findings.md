# macOS parity investigation at 456c7349

Prior card E91EF6C1-6592-4845-BE85-A92A29A9F6F5. Linux remains paused. No sign-off. Percentages below use the comparison runner's visible difference unless marked diagnostic.

1. **Baseline before focused runs.** The checked-in suite ledger combines revisions. Native UI has 70 unique passing cases from six revisions, leaving 304 without a pass. Four of 14 recorded invocations failed, including a 15-test invocation with five failures. Playwright has 374 unique macOS passes across 14 revisions and 13 Linux passes out of 358, explaining 387/732. Sixteen of 45 macOS invocations failed. Neither case map contains a result at this head. The CLI aggregate records 374/374 at 471ee5e4. The focused updates below supersede these baseline counts.
2. Tart 20261230T004317Z-50437, 1,622 messages. Prior cold/warm/p95/worst 357/148/18.2/150.3 ms. Fresh 399/157/18.5/136.7 ms, 59.31 fps, zero gaps in 2,160 samples. Two workers, unsuitable for attributing improvements. Instrumented frames ≥50 ms with step, offset and row count. Reuse and close the benchmark's message ports.
3. Same run, 84/84 atom captures and runner passes. See [all measurements](e801-comparisons.csv). Gallery light/dark 9.74/5.95 → 9.99/6.72, label 5.27/5.88 → 5.26/5.87. Menu 4.67/5.36 and overlay 0.83/5.27 remain visible. No visual fix established.
4. At default Tart size the empty Changes vertical center missed by 40.51 px and the case stopped before capture. Isolated 1920×1200 run 20261230T004458Z-52555 passed 1/1 with [48/48 fixtures](e801-comparisons.csv). Backlog 7.93%, waiting 7.06%, task 5.71%, chat row 5.28% unchanged. Bubble 8.02 → 8.05%, including different clock strings.
5. Same run. Account 35.20%, New Task 15.69%, Stop 11.79%, archive 9.23% unchanged. Native New Task uses a prominent AtomButton with a semibold AtomLabel. Electron uses a custom button.
6. Same run. Menu row 23.38%, Plugins 23.15%, provider 16.22%, tooltip 13.05%, Debug 11.36%, task context 9.74%, model 9% unchanged. A runner pass does not imply matching pixels.
7. Same run. Folder dark 30.77 → 30.94%, light 18.85 → 18.88%. The native dark reference shows a light sheet higher in the window and a different board underneath. Electron uses the active window appearance. Requires matched native capture before changing app-wide appearance.
8. Prior one 11-listener warning and four derived_inert warnings. Same isolated run after sharing one preload subscription per renderer had zero listener warnings and four derived_inert warnings. Both card and plugin effects already return cleanup functions. The old count alone does not demonstrate a leak.
9. OpenCode recovery passed in 20261230T004802Z-56540 and 20261230T005247Z-62391. Historical native attachments from /tmp/e17v/b3 vs Electron at half resolution, Lanczos, max channel delta above 16. Signed out (192×55) 5.445 → 5.123%. Login panel used the workspace blue (35,57,73 composite), while native used system blue (35,57,82). Connected (192×57) 7.474 → 7.474%. Glyphs still differ.
10. Same runs and metric, native 1280×852 cropped to 1280×820. Prior 2.406%, baseline 2.410%, after 2.033%. The content width excluded 48 px of padding in Swift. Correcting the box model moved both message edges 24 px. Paths and times differ. Both specs already exercised the panel on this branch. Added read-only, accessible title and reopened text checks. Codex failed before the stored turn ID arrived, showing Codex activity instead of Worked for despite a visible final answer. Reusing the timeline's completion predicate passed the isolated rerun 20261230T005033Z-61102 (10 s).
11. Historical title-only assertions. Initial real hover 20261230T004703Z-54549 captured New Task then missed Chat. 20261230T004917Z-57784 and 20261230T005127Z-62322 reached Schedule but failed to detect its tag via pixel subtraction. Switched to system window bounds.

Benchmark trace 20261230T005247Z-62391 passed, 290/149 ms open, p95 17.9 ms. Sweep frames over 50 ms at 285, 286, 588 and 592. Peak 149.994 ms at offset 143009.5 with 11 rows. Endpoint worst 203.968 ms. Zero gaps. Two workers. Port reuse did not resolve the stall.

Static checks passed for 374 CLI/UI contracts and 132 mapped fixtures. The generated matrix was unchanged.

## Fresh native comparisons

Native run 20261230T005732Z-71436 at 1920×1200 passed all four selected XCUITests in 387.055 seconds. Codex delegation 43.372 s, shortcuts 119.973 s, OpenCode recovery 48.983 s, whole-screen appearance 174.728 s. Exported xcresult attachments. The [48 matched measurements](e801-matched.csv) compare these images, resized to points using Lanczos, to 20261230T004458Z-52555 and 20261230T010932Z-83571. They count pixels with any absolute channel difference above 16 on a transparent canvas sized to the larger image. This differs from the [runner comparison](e801-comparisons.csv) against checked-in snapshots through 20261230T005405Z-65647.

* 2. Isolated 20261230T005625Z-71156 after caching the latest turn index passed at 317/152 ms open and 17.8 ms p95, 0 gaps, 18.8 ms worst endpoint. A 149.994 ms sweep frame remained at step 269. CPU profile 20261230T010826Z-75625 reproduced it at step 269, 166.9 ms. V8 samples around that interval mostly reported idle. The renderer trace does not identify a CPU-bound cause. Keep this open.
* 3. Label spacing changed from 10 to 8 points on macOS. Light/dark differences fell from 5.26/5.87 to 2.88/4.53%. Gallery 9.74/5.95% still differs. All 84 captures present on both runs.
* 4–6. Matched control frames use nearest point dimensions. Task card now 236×96 like native but still 5.76% different. A smoothing trial regressed all three card crops and was removed. Chat 5.285 → 4.887%, bubble 6.801 → 6.414%. New Task 15.694 → 7.222%, Stop 11.794 → 8.117%, archive 9.234 → 6.287%, account 35.200 → 34.255% (125 vs 122 points). Menu row includes both gutters, reducing 23.380 → 5.886%, context 9.744 → 7.210%. System menus and pickers remain open. Published New Task and Rename comparisons.
* 7. Capturing before seeding the busy board in the same Settings window as the theme menu brought light 19.185 → 17.156%, dark 30.954 → 30.595%. Sheet position, system appearance and file lists differ.
* 8. CDP console stacks showed the late name getter. Cancelled stale icon callbacks in the effect cleanup. Both 20261230T010439Z-74562 and 20261230T010932Z-83571 passed repeated navigation with zero listener and inert warnings.
* 9–10. Against the new native captures at matching point scale, the login block changed from 2.850 to 2.794% above 16 (any difference 43.902 → 12.576%), connected 4.934% unchanged. Published the login comparison. Panel 2.379 → 1.944% after removing 16 points of native window shadow on each edge. Fixture path and clock text still differ.

### Shortcut evidence

20261230T010642Z-67493 captured 10 system tags before the Tab assertion hit the fixture's added sidebar actions. 20261230T011129Z-85099 passed Tab and terminal toggling but missed Pause after clicking Send in the same position. Sending via Return passed 20261230T011330Z-89038 (1/1, 1.1 minutes), including physical hover, interrupted-turn markers and Catalog press count. All 15 window crops visually inspected and published. The native case captured 13 controls. Width and height in points follow, native then Electron.

| Control | Native | Electron |
|---|---|---|
| New Task | 137×18 | 136×18 |
| Open Chat | 189×18 | 188×18 |
| Archive | 182×18 | 181×18 |
| Plan | 201×19 | 200×18 |
| Repository | 139×19 | 138×18 |
| Schedule | 314×18 | 313×18 |
| Sidebar | 117×18 | 117×18 |
| Skills | 154×18 | 154×18 |
| Close | 73×18 | 72×18 |
| Back | 121×19 | 120×18 |
| Terminal | 241×18 | 241×18 |
| Pause | 158×19 | 157×18 |
| Catalog | 202×18 | 201×18 |
| Send | No attachment | 89×18 |
| Hide Chat | No attachment | 184×18 |

## Final scoped verification

At 456c7349 with local changes. Full cross-platform repeat remains with the dependent card. Linux was never started.

* Initial static UI review requested subscriber checks and native tag sizes. Architecture flagged profile overhead and tint ownership. Added real minimize/restore cycles verifying subscriber counts [1,1] then [2,1] after unsubscribe. Added tag frame checks, a system accent token and removed profiling from normal benchmarks. The first ledger invocation stopped at TypeScript compilation because a local rectangle shadowed window. Qualified the global and reran all four.
* Native 20261230T011708Z-92891 passed 4/4 in 377.855 s. The ledger now has 72/374 passing native cases, leaving 302 missing. Playwright 20261230T012404Z-93072 passed 4/4 in 2.8 minutes, 48/48 screen fixtures, 15 actual help windows, no target warnings. The macOS ledger has 374/374 across revisions. The combined count remains 387/732 with 13 historical Linux passes. Only four cases per macOS UI suite have fresh ledger results at this revision.
* The selected IDs in both runs were test_conversation_shows_subagent_delegation, test_opencode_missing_session_and_unavailable_provider, test_keyboard_shortcuts_press_buttons_and_name_them_in_hover_hints and test_whole_screen_appearance. Final OpenCode differences against the exported native reference were 1.947% panel, 2.794% signed out and 4.998% connected. These remain diagnostic. The benchmark is separate from the contract.
* Static task, UI and architecture reviewers approved the tracked diff SHA256 05aa7fa08d36c54cf4423f6f955f68644d19adf8f277f6ccddbee8224038587f after focused UI repairs. The same fingerprint was verified after runtime. Reports are separate unstaged documentation. No test doubles added.
* scripts/test-e2e.sh passed one full invocation in 1,610 s. Static 8 s, build 224 s, fixture 42 s and CLI/XPC 1,336 s. All 374 contract IDs matched exactly once with 374 passes and zero skips. The direct full gate is recorded here separately from the historical CLI aggregate. Both static parity checks passed and the generated matrix was unchanged.

The sweep outlier, native system surfaces and typography differences, nondeterministic timestamps and paths, and missing historical native cases preclude complete parity. No tolerances were relaxed.

## Visual exception approved 2026-12-30

Group 1 (finding 7) is accepted for visual sign-off for `screen-settings-folder-sheet-dark` and `screen-settings-folder-sheet-light`, including sheet position, appearance and underlying board differences. Keep the raw measurements, captures and functional chooser tests. This exception leaves comparison thresholds unchanged.

## A9D3 follow-up on integrated 36057311

Fresh isolated 1920×1200 Tart profiles, test_whole_screen_appearance. Native 20261230T060920Z-57592 (xcresult attachments), Electron baseline 20261230T061257Z-60008, repair 20261230T062732Z-79534. [All 15 measurements](a9d3/matched.csv) use the E801 matched method above, with no alignment offsets or threshold changes. Each strip shows native, before and after. The percentages precede enlargement for viewing.

* [Group 2](a9d3/group-2.png). Plugins now measures 416 points wide and the provider picker 144. Plugin glyphs, separator contrast, blur and translucent backgrounds still differ. Debug uses the system menu and its standard measurement is unchanged.
* [Group 3](a9d3/group-3.png). The first model has real focus and a visible ring on pointer open. The task menu uses the system text rounding adjustment. Symbol weights, corners, slider and outline edges differ.
* [Group 4](a9d3/group-4.png). Account text is closer but still 125 vs 122 points with different glyph spacing. The help tag is still 188 vs 189. Button masks, bezel edges and font weights remain distinguishable.
* [Group 5](a9d3/group-5.png). Title and date alignment improved on all three cards. The bubble now measures 73 points high. Font rasterization, card edges and live timestamp text still contribute.

For a separate diagnostic, the repair run also saved the system menus and help tag at display resolution. Applying the same Lanczos reduction to both apps gives Plugins 12.981%, Debug 3.146% and Chat 0.999%. The regular Electron path uses sips. These figures explain part of the discrepancy and do not replace the original measurements. Debug and Chat remain AppKit surfaces with real menu and hover interactions. Full repeat parity stays on its existing card.

Verification on the reviewed Electron source and test diff (SHA-1 5161def6e09d1ce1348a2ce4faf50144ea72b40d). Task, UI and architecture approved after narrowing Stop to the composer and adding direct geometry and styling checks. The original date translation failed the existing Waiting card assertion and was removed. CLI/XPC passed 374 distinct cases without skips in 1,601 seconds. Focused Playwright confirmation 20261230T065749Z-54473 passed 1/1 in 67.802 seconds with 48/48 captures. Twelve requested crops repeated pixel-for-pixel. Plugins measured 16.595%, Debug 11.333% and the timestamped bubble 5.508% on confirmation. The charts retain the first reviewed run. Linux remains paused.
