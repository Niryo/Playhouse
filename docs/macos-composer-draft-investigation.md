# macOS composer investigation, 17 December 2026

At f494e02e I reproduced the loss of an uncommitted accent during an externally started Claude turn. The previously committed text survived. There is no evidence here that the same mechanism erased an entire sentence on December 16.

## Repeat the probe

In Tart, adapt test_claude_agent_image_published_during_active_turn temporarily. Use its isolated Claude fixture, start conversation send via startCLIProcess with the fixture's publish-image-during-active-turn trigger, wait for image-turn-ready **before** opening the task and leave the fixture waiting. In NativeChatEditor.updateNSView sample the booleans and byte counts below immediately before the assignment guard. Sample the accessibility value and a fresh taskRecord at checkpoints, comparing strings locally and printing only sizes and equality. Run through scripts/test-ui-tart.sh with the focused case. The temporary changes and filtered output from this run are in /tmp/draftProbe.AhBD3d/{probe.patch,trace} on the host until cleanup.

1. Click the editor, type 36 ASCII bytes with typeText and wait two seconds.
2. On a layout with Option-E as the acute dead key, use typeKey("e", modifierFlags: .option), sample, then typeKey("e", modifierFlags: []). A composed é would add two UTF-8 bytes. Check hasMarkedText during the intermediate update. A run without marked text cannot verify this path.
3. Go back to the board, open standalone chat, reopen the task, append 13 bytes, publish three 1×1 PNGs sequentially through the CLI, append 14 bytes, release Claude and append another 14 bytes through completion. This exercises image arrival separately from the accent. It does not simulate large-image rendering pressure.

## Trace

Guest UTC, 17 December. Counts are UTF-8 bytes. Native samples precede reconciliation. Store reads are separate snapshots, never inferred from the field. No composer handoff during these steps.

| Time | Observation | Native | Model | Store |
|---|---|---:|---:|---:|
| 15:09:52.225 | Settled accessibility read | 36 | — | 36 |
| 15:09:52.327 | A, first responder, focus false, marked | 38 | 36 | — |
| 15:09:52.336 | A, still first responder, mark gone | 36 | 36 | — |
| 15:09:52.526 | Before second key | 36 | — | 36 |
| 15:09:52.598 | A, second key | 37 | 37 | — |
| 15:09:53.788 | Settled | 37 | — | 37 |
| 15:09:58.648 | B, new editor before restoration update | 0 | 37 | — |
| 15:09:58.742 | B, restored | 37 | 37 | — |
| 15:10:01.239 | Reopened | 37 | — | 37 |
| 15:10:05.473 | After images, still running | 64 | — | 64 |
| 15:10:09.278 | After answer | 78 | — | 78 |

All six accessibility reads equalled the persisted string. The record exposed no draftEditedAt in this probe. No hardware keyboard, inline prediction or autocorrect was exercised. Both focused Tart cases passed their existing assertions. The exploratory observations did not assert accent preservation.

## Interpretation and proposed fix

NativeChatEditor.swift lines 127–132 require both focus binding and AppKit responder ownership to suppress replacement. In all 96 first-responder update samples the binding was false. The reason for the focus discrepancy is still open. At the first mismatch the guard therefore permits editor.string = text and undo removal during composition. The next update shows the mark lost. The 9 ms interval precedes the 750 ms debounce. The mismatch itself is normal during composition. Overwriting it loses input before textDidChange can propagate a committed character. The later empty editor is a different instance restored from its model.

Protect active AppKit marked text from incidental model reapplication independently of the focus binding. Track the last synchronized value and distinguish explicit replacements from stale echoes. Reconcile at commit or cancellation, honoring newer deliberate send, queue, restore and clear operations. Avoid unconditionally ignoring changes while focused. Test the same sequence with an assertion for the exact composed suffix, preservation after autosave and reopen, cancellation, IME replacement ranges, genuine focus loss, undo, and handoffs during composition.

ComposerDraftModel separates text from settledText. The transcript observer schedules autosave. ConversationStateHandling.loadConversation only restores into an unchanged blank clean draft and persists dirty input at that check. Separately test typing after that check while goalRead is still awaited. Loading suppresses scheduling and its defer does not itself reschedule. This potential save gap was not observed. followHistory refreshes messages and activities. A pending bubble outside the history page is a separate transcript issue. persistDraft serializes writes per model, skips unversioned empty writes and supplies an expected revision for clears. BoardPromptPersistence.saveDraft rejects mismatches. A view holding the current revision can still clear it.

## Control and next capture

The supplied December 16 record (Jerusalem time) shows 39 bytes saved by 07:22:18, no logged clear before the 07:23:35 report, then 61 through 184 bytes. Sizes cannot establish continuity. At 07:24:20 queue acceptance preceded the empty save. At 07:24:22 queued steering put the warning in history and drained the queue. Acknowledgment followed at 07:25:03. The task was unavailable for independent reread. December 7's unexplained zero write remains unresolved.

submitDraft routes Return during a turn to queueDraftForAfterTurn. Only successful queueMessage calls clearHandedOffDraft. Steering a queued row uses that stored message. Direct steerCurrentTurn instead shows a local bubble and clears before remote acceptance. test_composer_draft_autosaves_during_active_turn checked active-turn persistence and the direct steer and queue clears with a Codex fixture. It did not replay the historical queued-row steer.

For a real occurrence, use an opt-in bounded local trace around make/update/dismantle, responder and visibility transitions, marked range changes, delegate callbacks, model setters, restore, debounce scheduling/cancellation, write request/skip/result and handoff acceptance. Include UTC and monotonic sequence, task, turn, view/model/editor IDs, actual responder and focus binding, byte counts and equality, expected and actual revision, and origin (edit, restore, autosave, send, queue, steer, deliberate clear). Never log strings, keystrokes or clipboard data. Preserve the buffer immediately on disappearance before retyping or reopening. Compare the first native mismatch with the first model mutation and first accepted store write. Use a physical keyboard with prediction and correction individually enabled and disabled. This trace is not installed in the shipping app.

## Capture with the marked-text fix

The composer now protects AppKit's marked text when SwiftUI re-renders with the same last synchronized text, even when the SwiftUI focus binding is false. A changed backing value can still update a composer that does not own SwiftUI editing focus. The change preserves AppKit's existing delegate delivery.

The diagnostic writer records metadata to the normal rotating `Diagnostics.jsonl` files. Copy both files soon after a disappearance and filter by the affected task UUID. If the field is still blank, capture the time before typing again or reopening the task.

- `composer.editor` identifies the native editor and composer instance. It records creation, dismantling, focus and visibility changes, marked text, text byte counts, and equality to the editor binding. `apply_backing` records the state immediately before an assignment. The editor binding belongs to the editor atom and can briefly differ from the conversation draft model.
- `composer.draft` identifies the same composer instance and records model replacements, restored snapshots, handoff reasons, and save requests. It includes the active thread and turn information when available. Routine growing editor input is summarized at save time.
- `task.draft.write.*` identifies the store write and records revision checks. Match `writeRevision` to the composer request, then inspect the stored byte count or the reason the write was skipped. A normal queued clear follows `queue_accepted`. A local direct steer can log `steer_started` before its provider result arrives.

The new events carry metadata only. Draft text, marked characters, key values, clipboard data, and attachments are excluded. Rotation still bounds how long the trace remains available.
