# Chat and transcript comparison on macOS

The 38 pairs in Playhouse task `1DF1A84F-2629-43A6-A0C4-12A98E999319` show native on the left and Electron on the right. The starting revision was `6711f24a`. Initial reproduction covered 16 distinct cases. Native passed 16, Electron passed 14 and failed on comment entry and side chat selection. The earlier report's percentages came from a different revision.

## Measurements

| Current native reference | Electron before | Electron after |
|---|---:|---:|
| Standalone dark | 2.02% | 1.95% |
| Standalone light | 1.80% | 1.71% |
| Transcript dark | 3.69% | 3.68% |
| Transcript history dark | 3.00% | 3.00% |
| User bubble dark | 7.98% | 7.94% |

A pixel counts when any channel differs by more than 16. Comparisons include text, scrolling, pointer state and image content. No masks or tolerance changes. The shared Tart display ran at 1920×1200, 2× for final pairs. Screen fixtures use 1680×900 CSS pixels with Lanczos downsampling of native captures. Window cases use 1280×820 windows where possible, removing XCTest's 32-pixel outer desktop margin and padding unequal extents with black. Chat windows grew to different widths. Side chat placement, scroll offsets in the copy and image cases, and generated image noise contribute to residual differences. The percentages describe the full frame unless explicitly labeled as an element.

## Findings and regression checks

1. **Shared composer, 01–08.** Standalone, side and page chat use the shared editor and composer controls. Checks cover provider selection, plan, goal, icon placement, header divider, centered prompt, parallel placeholder order, History menu and dropping into the draft.
2. **Message details, 09–14.** Checked question contrast and spacing, spoked spinner, 620-point user column, timestamps and compact rows. Native CopyMessageButton uses `hover.isHovering || didCopy`. The tests check pointer-away and hover states and full Markdown copying. A settled answer alone does not force visibility.
3. **Comments, 15–20.** Both providers retain freeform text while validated current and legacy comment envelopes stay hidden during generation, after settlement and on reopen. Provider input retains the context.
4. **Activity and recovery, 21–28.** Holding Stop before release isolated stale activity from screenshot timing. Checks cover the idle activity label, command title priority, Sonnet capitalization, omission of zero seconds and the pre-restart message preceding compaction. Native still shows Thinking above that message during active generation. Stored history keeps Before restart. and After restart. The Claude stream now emits completed progress before the next delta, separating the live watcher reply. Reattached standalone chat preserves both messages. The lifecycle test had dismissed the notice before capture. Electron also needed the alert listing kept worktrees alongside the banner.
5. **Automatic messages and images, 29–38.** Checks cover trailing labels above bubbles, eight wrapped lines, chevron-first expansion and collapse, and 220-point square previews on scroll, later turns and reopen. The published image in 37 is a transparent 1×1 PNG. Decode and 420-point preview checks confirm its presence despite the blank appearance.

## Published pairs

| Pair | State | Difference | Regression case |
|---|---|---:|---|
| 01 | Standalone chat, dark | 1.95% | `test_whole_screen_appearance` |
| 02 | Standalone chat, light | 1.71% | `test_whole_screen_appearance` |
| 03 | Codex standalone controls | 6.26% | `test_standalone_chat_separate_model_and_pages_round_trip` |
| 04 | Claude side chat | 6.40% | `test_side_chat_forks_claude_conversation_read_only` |
| 05 | Codex side chat | 10.89% | `test_side_chat_forks_codex_conversation_read_only` |
| 06 | Page History menu | 8.43% | `test_plugin_enable_disable_and_builtins` |
| 07 | Page drop into draft | 8.66% | `test_plugin_enable_disable_and_builtins` |
| 08 | Parallel placeholder above empty prompt | 6.67% | `test_parallel_chat_bubble_close_refused_while_generating` |
| 09 | Question, spinner and user bubble | 3.68% | `test_whole_screen_appearance` |
| 10 | Transcript history and tool rows | 3.00% | `test_whole_screen_appearance` |
| 11 | Settled answer with pointer away | 10.55% | `test_assistant_reply_copy_message_copies_full_markdown` |
| 12 | Copy on hover | 16.94% | `test_assistant_reply_copy_message_copies_full_markdown` |
| 13 | Restored timestamp | 5.64% | `test_codex_message_timestamps` |
| 14 | Tool activity with Thinking | 3.04% | `test_conversation_shows_mcp_and_dynamic_tool_activity` |
| 15 | Codex comment running | 1.72% | `test_conversation_persists_unsent_comments` |
| 16 | Codex comment settled | 6.81% | `test_conversation_persists_unsent_comments` |
| 17 | Codex comment reopened | 6.20% | `test_conversation_persists_unsent_comments` |
| 18 | Claude comment running | 2.09% | `test_conversation_persists_unsent_comments` |
| 19 | Claude comment settled | 2.12% | `test_conversation_persists_unsent_comments` |
| 20 | Claude comment reopened | 1.95% | `test_conversation_persists_unsent_comments` |
| 21 | Stop held with typed follow-up and active command | 2.23% | `test_codex_stop_reaches_message_waiting_behind_stopping_turn` |
| 22 | Compaction before restart | 2.21% | `test_claude_compaction_shows_one_row` |
| 23 | Running command title | 2.27% | `test_long_command_activity_title_is_previewed` |
| 24 | Watched live replies | 2.04% | `test_turn_events_stream_to_a_watcher_that_did_not_send` |
| 25 | Settled watcher | 1.92% | `test_turn_events_stream_to_a_watcher_that_did_not_send` |
| 26 | Claude reattached chat | 9.26% | `test_standalone_chat_reattached_turn_without_close_turn_uses_fallback` |
| 27 | Codex reattached chat | 8.87% | `test_standalone_chat_codex_turns_survive_daemon_restart` |
| 28 | Kept worktrees notice | 4.58% | `test_task_lifecycle_rollout_clears_records_and_clean_worktrees` |
| 29 | Automatic background result | 4.62% | `test_codex_follow_up_queued_during_background_wait_runs_next` |
| 30 | Collapsed Claude notice | 4.07% | `test_claude_long_automatic_notice_is_compact` |
| 31 | Expanded Claude notice | 7.24% | `test_claude_long_automatic_notice_is_compact` |
| 32 | First deferred image | 3.39% | `test_conversation_history_defers_earlier_images` |
| 33 | Second deferred image | 12.02% | `test_conversation_history_defers_earlier_images` |
| 34 | Image after later turn | 11.00% | `test_conversation_history_defers_earlier_images` |
| 35 | Large image sent | 9.44% | `test_claude_large_image_message_reaches_idle_agent` |
| 36 | Large image reopened | 7.46% | `test_claude_large_image_message_reaches_idle_agent` |
| 37 | Agent-published transparent image | 2.95% | `test_claude_nudged_turn_work_stays_in_conversation` |
| 38 | Nudged turn after later turn | 5.00% | `test_claude_nudged_turn_work_stays_in_conversation` |

## Combined verification

The focused macOS ledger contains 38 passing CLI/XPC cases (110 seconds), 38 passing native XCTest cases and 39 passing Playwright cases. The runner reused the shared playhouse-ui VM. A GPU restart forced a restart of that VM and a rebuild. Native whole-screen capture passed on retry after a New Task timeout. Seven native captures needed 2× recapture. Comment capture was refreshed separately. Playwright initially passed 34 of 38. Affected reruns covered editor targeting, compaction, menu state and page capture. The final audit found no missing or failing focused cases.

Static checks passed for 371 contracts, 132 visual fixtures, module boundaries, atom composition, Electron type checking and whitespace. Task and UI reviews approved fingerprint `6a45e3723370c7b31b6dd8b4d85b4a4052d7d62e` excluding generated run results and this report. Architecture review identified a remaining risk if reconnection precedes assignment of a durable turn ID. Commentary could fold into the wrong reply in that interval. Both provider restart fixtures passed. Linux and full cross-platform sign-off remain outside this run.

The following cases supplement those in the table across all three suites.

- `test_claude_stop_interrupts_thinking_turn_and_waits_for_response`
- `test_codex_stop_interrupts_thinking_turn_and_waits_for_response`
- `test_conversation_adds_ordered_text_annotations`
- `test_conversation_open_reads_reconciled_history_and_shows_loading`
- `test_parallel_chat_bubble_runs_alongside_and_returns_to_its_placeholder`
- `test_plugin_surfaces_receive_context_and_host_access`
- `test_standalone_chat_claude_fallback_classifier`
- `test_standalone_chat_new_page_skips_last_page_context`
- `test_standalone_chat_page_anchors_jump_and_recall`
- `test_standalone_chat_page_sessions_isolate_context`
- `test_standalone_chat_recalls_loaded_pages`
- `test_standalone_chat_reply_shows_turn_token_usage`
- `test_standalone_chat_saved_question_controls`
- `test_standalone_chat_stays_loaded_behind_open_task`
- `test_standalone_chat_stop_dismisses_question`
- `test_standalone_chat_answer_stays_final_around_close_turn`

Playwright also covered `test_conversation_shows_context_compaction`.
