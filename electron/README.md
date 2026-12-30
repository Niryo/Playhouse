# Playhouse Electron

Run commands in this directory with Node 22.15+ and pnpm 10.28.2.
Point `PLAYHOUSE_BIN` at a directory containing matching `playhouse-cli`
and `playhouse-daemon` executables. On macOS use the native Debug
app's Contents/MacOS. On Linux use a Debug build with its
`playhouse-identity.json` alongside the executables.

```sh
pnpm install --frozen-lockfile
pnpm check
pnpm start
pnpm test
```

File → New Window opens another view of the same board. New Task opens
the new pending task's conversation, and an existing card opens its
task's. The conversation shows the saved prompt in its composer; Back saves
the draft. Conversation execution and repository choice belong to later
ports.

## Window chrome and navigation

`src/main/window.ts` gives board windows the native main window's chrome: titled by
`PLAYHOUSE_WINDOW_TITLE`, else `Playhouse — <PLAYHOUSE_WORKTREE_LABEL>`, else Playhouse, 1280 × 820
by default and at least 980 × 640, with no system title bar. The renderer draws the 32-point
title bar (`shell/TitleBar.svelte`). On macOS it sits under the traffic lights, and the menu bar
carries Settings… (Cmd-,), Plugins and Debug. On Linux the window has no window-manager frame,
and the bar holds the title, Debug, Plugins, Settings (Ctrl-,) and the Minimize and Close buttons.
The first window reopens at the frame it closed with (`windowFrame` in `electron-preferences.json`)
when that frame still lands on a display. Command-N is New Task, as natively, so File → New Window
has no shortcut.

`shell/navigation.svelte.ts` holds what a window shows; there is no router or URL. The board
(`shell/Board.svelte`: header, 216-point sidebar, columns, standalone chat overlay, Done archive)
stays mounted and live. A task conversation (`shell/TaskView.svelte`) or, on Linux, the Settings
page covers it. While covered, the board is inert, hidden from assistive technology, and its shortcuts are
off. Back (Cmd-[) shows it again with its scroll positions, the open chat and focus on the control
that opened the task. New Task creates the pending Untitled task through the shared manager
(`task new`). Its conversation opens empty at once, with no history read, and shows its first
turn (the sent message, the reply, a question form) as soon as it is sent. Back saves the composer's draft as the task's unsent prompt, discards a new task
nobody added work to (`task delete --if-empty`), and returns.

`shell/shortcuts.ts` mirrors `AppShortcut`. Every shell button with a shortcut names it in its
hover hint, as `AtomShortcut.help` does ("Create a new task (⌘N)", "(Ctrl+N)" on Linux). The Plugin Catalog opens in a separate window on both platforms.

## Board and task lifecycle

`shell/board/model.ts` builds each column and card as an atom tree, the way the native
KanbanBoardView and TaskItemView compose atoms: the column order and stacking (Blocked over
Backlog, Waiting Response over In Progress, then Review), the Waiting Response tint, each card's
title, live progress row, status message, working or idle time, the Send arrow for a Backlog task
it can start, its epic and label tags, its clock badge, and its context menu (Move to Done, Move to
Review, Add to Epic, Labels, Rename, Delete). The board
refetches tasks on the daemon's events, so a status, progress or title change from the CLI or an
agent shows at once, and a restart reads the same store. A card drags (HTML5, carrying its task
ID) onto a column or the Done drawer at the right edge, which opens while a Waiting Response,
Blocked or Review card is held. Moves, renames (`shell/board/RenameSheet.svelte`), starts and
deletes go through the same bridge operations as the CLI (`task move`, `task rename`,
`task start`, `task delete`); their failures and the unmerged pull request and discard-changes
confirmations raise the native alerts (`shell/Alert.svelte`). Command-F opens the board search,
and `shell/DoneArchive.svelte` pages and searches Done tasks 40 at a time.

## Epics, labels, dependencies and scheduling

`shell/board/organize.ts` builds the Backlog's epics (EpicItemView: the card in its color, the
header that opens and closes it, the waiting, in progress and done counts and their task lists,
the green check, Rename Epic and Delete Epic in its right-click menu), the card tags, Add to Epic
and the Labels sheet as atom trees; `shell/board/EpicItem.svelte` puts the waiting tasks' cards in
the open epic and `shell/board/TreeSheet.svelte` presents the sheets. Every change goes through
the daemon's `epic`, `label`, `task dependency` and `schedule` operations, the CLI's, through one
validated `organize` IPC call (`organizeRequest` in `src/main/bridge.ts`).

The task header shows the status and, beside it, the Dependencies button
(`shell/DependencyLinks.svelte`): a popover of status-colored links that open their tasks, and
Add dependencies, whose choices the daemon lists (`task dependency choices`) and which reports a
refused save, such as a cycle, in the sheet. A Blocked task's status message sits below them.

The composer's schedule button and Send (`shell/ComposerSchedule.svelte`, with
`shell/board/schedule.ts` for the hint's state and wording) arm a one-time or recurring schedule,
which Send saves with the draft (`schedule set`); Done saves a moved time on a task already
scheduled, and Remove clears it. The sidebar's Scheduled Tasks button opens
`shell/board/ScheduledTasks.svelte`, the plugin's popover: its rows open, pause and resume, run
now, open the last run and delete (after the plugin's confirmation inside the popover), and New
Task opens a task with the hint on Recurring. Sending a message from the composer belongs to the
conversation port, so Send stays disabled until a schedule is armed.

## Conversation transcript

`src/renderer/conversation` draws a task's or the standalone chat's history from the daemon's
store, never from a fixture. `store.svelte.ts` reads the newest 80 messages with the task
(`conversation history --limit 80`, with `presentation`, `deferImages` and `deferToolCalls`),
reads 80 more before the oldest as the reader nears the top, fills deferred images
(`conversation images`) and tool-call groups (`conversation tool-calls`) as their rows show,
and follows a running turn over `conversation.events.subscribe` (text deltas, progress, final
answers, activities, steered and queued messages, completion). While the task is idle the watch
waits for its next turn (`awaitNextTurn`, `conversation watch --await-next-turn`) and joins it as
it begins, so a turn a CLI send or a schedule starts streams from its first update; the daemon
streams a turn only to watchers present when an update happens. The stream doesn't carry the
turn's prompt, so the daemon counts the prompt as unstreamed history when a watcher waited for
the turn (`ConversationTurnEvents.hasNextTurnWatchers`; a window following its own turn isn't
told, so it doesn't reread mid-turn), and the window reads it. The bump is broadcast, so while
such a window waits, a native window sending on the same task still rereads mid-turn, and the
Electron composer's own idle watch counts too; the follow-up is to publish
the recorded prompt in the turn's stream (a `user_message` update that native already ignores)
and drop the bump. Two more follow-ups: the composer's own turn's updates should not also arrive
through this watch; and the native window still joins
a turn it didn't send only once the turn runs, so it can miss that turn's first output until it
settles (a bounded snapshot of each running turn in `ConversationTurnEvents` would serve both and
windows opened mid-turn). As natively
(ConversationStateHandling), it re-reads history on the daemon's turn state (a turn starting
that it didn't send, a turn ending, a new conversation revision while it isn't streaming, history
written outside the stream while it is, a Goal turn on the task's Codex thread, or a new daemon
connection after a restart) and on a board change only while no turn streams here, so a followed
turn reads no page it already has. Output streamed but not yet recorded
stays across those reads while the turn runs, and a watch that waits for a turn another process
holds (`awaiting_turn`) keeps it too. Claude compaction updates supersede a row still in progress
under another id (`upsertCompaction`). `presentation` gives each message
the text the native views show and, for a Playhouse-sent message, its sender label
(`ConversationDisplayText` in PlayhouseCore), so the window does not repeat that classification.

`timeline.ts` is the native ordering (ConversationHistory and the transcript rows): user and
automatic messages, replies with their provider, time, copy button and turn token line, inline
tool calls of earlier turns after the message written before them, the latest turn's Working
for / Worked for disclosure with its progress messages, calls and agents, compactions, subagent
rows and provider boundaries. Replies render with markdown-it (raw HTML off, parsed once per text);
code fences are highlighted by Shiki in a worker (`highlight.worker.ts`: grammars load on
demand, blocks over 12,000 characters stay plain, a bounded cache), in the native palette.
Token lines follow `ConversationTokenUsage.line` from the daemon's four recorded counts (its total
is computed, never sent), with `lineDescription`'s exact counts as their tooltip: a call's line
beside a reply's time (wrapping in the chat's narrow column), at the bottom of a Worked for row
beside its duration or of a progress message, and under an inline call, shown once a collapsing
row is expanded; a turn's counter under its last reply is a button whose tooltip ends "Click for
Token Stats" and which opens Token Stats for that turn (`conversation/tokenStats.ts`, whose opener
the window's Token Stats host registers). Follow-up: `presentation` could ship each line and its
tooltip text so the formatting lives once, in Core.

`Transcript.svelte` virtualizes the rows with TanStack Virtual, keyed by message and measured as
they render: opening shows the newest turn from its first message (with filler under a short
turn) or the bottom while a turn runs; at the bottom it follows new and growing rows; elsewhere a
prepended page or a row resizing above keeps the row under the reader in place (`anchorTo: 'end'`).
Text selection goes through `design/selection.ts`; links open in the browser through main, which
allows only http, https and mailto. Native has no find-in-transcript; the standalone chat's pages,
their anchors and search belong to the parallel-chats port, as does the composer to its own.

`tests/conversation-benchmark.spec.ts` is the POC's long-history benchmark against this
transcript (1,622 stored messages; open time, paging, sweep and endpoint cadence, gaps, memory):
`scripts/test-ui-tart.sh --electron --case bench_conversation_long_history`. It runs only when
selected by name. It samples each frame as painted (after the frame's ResizeObserver pass, which
measures rows that mount during a scroll; the POC measured every row up front instead).

Results of two runs in the Tart VM on 2026-12-25 (1280×820 window, 1,622 messages, 600 sweep
frames and 120 endpoint jumps, 2,160 samples): run A ran alongside the 50 conversation cases, run B
with 5 others. The POC's Svelte trial ran directly on the Mac (spikes/electron-poc/REPORT.md).

| | This transcript (Tart) | POC Svelte trial (Mac) |
| --- | --- | --- |
| Open | cold 234 (A) / 291 (B) ms, warm 87 / 85 ms, from the board click until the newest page is shown, plus two frames | reader 309–388 ms from component mount; window 473–734 ms |
| Page in all 1,622 | 1.35 / 1.77 s, 80 at a time as the reader scrolls up | loaded and measured up front |
| Sweep | 54.5 / 59.1 fps, p95 19.4 / 19.7 ms, worst 268 / 133 ms | 56.6–59.7 fps, p95 17.4 ms, worst 50–284 ms |
| Endpoint jumps | 49.7 / 60.0 fps, p95 20.4 / 19.3 ms, worst 267 / 22 ms | 59.9–60.0 fps |
| Gaps | run B: 0 of 2,160 samples, at most 14 rows mounted, 294,207 px of history | 0 of 6,480 hit tests, at most 17 mounted |
| Memory | renderer 291 / 311 MiB, all processes 622 / 640 MiB | 268–276 / 519–548 MiB |

Run A's gap and peak counts are not shown: its benchmark also counted the message's inner `.row`
elements (fixed since), so they were invalid. The machines differ (a VM against the host), so the
numbers compare in kind rather than exactly. Run A's few long frames (up to 268 ms) are not yet
explained, so the worst frame is a follow-up to watch. Memory is higher than the POC's because the
window also holds the board, the daemon connection, Shiki's worker and the real rows (Markdown,
tool calls, images).

### Metal presentation stalls in macOS guests

On 2026-12-30, two isolated Tart runs at #645 and two with software compositing used fresh
profiles, the same fixture and window above, and Chromium tracing during the 600-frame sweep
and 120 jumps. Times in milliseconds, with p95 and worst measured between animation frames.

| Run | Cold / warm | Page all | Sweep fps | Sweep p95 / worst | Jumps p95 / worst |
| --- | --- | --- | --- | --- | --- |
| Before 1 | 343 / 135 | 1349 | 59.2 | 18.0 / 150.0 | 17.9 / 19.3 |
| Before 2 | 315 / 114 | 1360 | 59.3 | 18.1 / 116.7 | 17.9 / 20.1 |
| After 1 | 265 / 111 | 1392 | 60.0 | 19.9 / 22.7 | 19.5 / 21.0 |
| After 2 | 243 / 118 | 1486 | 60.0 | 20.2 / 22.9 | 19.4 / 21.1 |

The stalls at steps 273 and 284 overlapped 179.9 and 103.8 ms waits in
`ImageTransportSurfaceOverlayMac::Present` → `CALayerTreeCoordinator::ApplyBackpressure`
on Apple's paravirtual Metal device. Neither trace after the change contained that path.
Electron uses software compositing for all windows on ARM64_VMAPPLE guests only. The p95
increased slightly. These results do not measure physical Macs or explain every historical stall.

All four runs covered every sampled point. Both fixed runs reached the top from the bottom
and hit all 120 endpoints. The benchmark saves `frames.pftrace` alongside `benchmark.json`.
Align its `sweepStart` mark with the reported stall offsets and inspect the surrounding
presentation and renderer tasks. A gap of 100 ms or more in either phase fails the benchmark.

## Composer and turn controls

`shell/composer` ports the native composer (ComposerView, TaskConversationComposerView,
ConversationComposerFlow, ConversationStateHandling). `ComposerState` keeps what the window
shows between reads and runs every action as the bridge command the native window and the CLI
run (`conversation(op)` and the streamed `runTurn(request)` in the preload), so the daemon's
managers decide every outcome:

- **Editor.** CodeMirror 6 (`ChatEditor.svelte`), 14 pt, 28 pt tall up to twelve lines. Return
  sends, or steers while a turn runs; Shift-Return adds a line; Command-Return (Ctrl-Return on
  Linux) steers. While the `@` or `/` menu is open it takes the arrows, Return, Tab and Escape.
  Pasted or dropped images go to the main process (`attachments.ts`), which encodes them as the
  native window does: PNG, or JPEG at 1600 px when the picture is over 10 MB, at most 8. Decoding is
  synchronous in Electron's `nativeImage`, so at most nine files are decoded per call (one past
  the limit, to report it) and other IPC runs between images.
- **Draft.** The draft and its images autosave 750 ms after typing (`task.draft.save`). An empty
  draft is written only against the revision this window saved. A record read while this
  window's own write is in flight never replaces the composer, and the board's records, which
  leave the draft images out, never clear them. A send first saves the typed text
  and passes its revision as `composerSubmission`, so the daemon puts the prompt back if the turn
  is stopped before it starts (`turn_stopped`). Any other failed send asks history whether the
  prompt was recorded (`checkSubmission`); if it was not, the text and images return to the
  composer with the error.
- **Turns.** Send runs `conversation.send` with the mode and model. Stop runs `conversation.stop`,
  retrying while this window's send has not reached the daemon, and asks "Stop background work?"
  when the daemon returns a confirmation. Steer runs `conversation.steer` (a missed steer is
  queued). Queue message and the queued rows (Steer, Edit, Copy, Remove, Retry) run
  `conversation.queue*`. The transcript keeps streaming through its own watch. The composer shows
  its prompt at once as a local message, which the next read replaces with the recorded copy.
  A steer it shows continues the running turn (`liveSteerMessageIDs`), so the turn's work stays
  above it until the provider records it inside that turn. A send that ends because the reader
  stopped it, or paused or cleared the goal it was pursuing, shows no error, as natively. Stop All
  confirms the ID the "Stop background work?" alert showed, which the composer keeps after the alert
  closes. When the daemon goes away mid-send, the main process follows the turn once the daemon is
  back (`conversation.events.subscribe` with `awaitHeldTurn`), as `RemoteConversationManager.send`
  does, instead of failing the send. A prompt the CLI submitted that history hasn't recorded yet
  (`unrecordedSubmittedPrompt`) shows as the user's bubble.
  An approval the provider asked for and Playhouse denied shows as the orange notice above the
  box (`action_notice`, `codex-action-notice`) until the next send.
- **Controls.** Plan mode is kept per task in `localStorage` and sent as `mode`, as the native
  task preference is. Optimized context runs `context-mode.set`. Goal is offered where the daemon's
  `provider.get` says the provider supports it; it sets a Codex goal (the draft is cleared first,
  as native `goal_submit`) or sends Claude's `/goal`. The provider menu runs `provider.set`, then shows the capabilities
  notice. The model popover reads `conversation.models` and commits `model.set` and `effort.set`
  when it closes. As `DaemonClient.warmModelCatalogs` does, the main process refreshes each
  provider's model cache (`monitor.models`) once the daemon first runs, and the composer's cached
  read waits briefly for it, so the empty conversation names the model ("Send a message to Codex ·
  Luna."). As `DaemonClient.checkModelCatalog` does, a cached read for a provider whose executable
  changed since it was last seen (its resolved path, modification time and size) refreshes the
  cache first, so an upgraded CLI's models show. Start Implementing sends the plan handoff in Code mode.
- **Menus.** The `@` menu reads `mentions.list`. The `/` menu reads `slash.list` and runs
  `slash.run`, then applies the host calls it records (`composer.setMode`, `openSkills`,
  `openURL`).
- **Questions.** The form appears above the box, not inside the transcript, which is
  virtualized. Submit answers runs `conversation.answer_user_input`, and an answer the agent
  refuses comes back with the native error. Codex's asynchronous questions render as cards in the
  assistant message (`AsyncQuestionCard`): Send answers runs `conversation.answer_async`, and a card
  reads Answered, Pending (its answer is queued: the composer publishes its queue to the cards) or
  Skipped (a later message superseded it).
- **Suggestion and goal.** The prompt suggestion chip and the active goal's row (pause, resume
  and clear) read and act through `conversation.suggestion*` and `conversation.goal`. While a turn
  waits on background work for the reader (`waitingReplyTurns`), only that turn's suggestion shows,
  and clicking it runs `conversation.suggestion.send` with `expectedWaitTurnID`. Once the
  conversation is shown, a task waiting for the reader with no suggestion asks
  `conversation.suggestion.recover` for a generated one, as `refreshPromptSuggestion(recover:)` does.

The window's requests carry `__guiRuntime`, as `DaemonClient`'s do, so the daemon follows the
Goal turns and Codex threads the window reads and sets.

The question form is a transcript row: `Composer.svelte` builds it and publishes it as the
store's `trailing` row, so it scrolls with the messages and the transcript pins it into view.
Goal generations follow the native preferences (`goalAchievements.ts`): each met goal adds a Goal
achieved row inside its turn's block, and the goal row above the composer shows the elapsed time
and expands to its objective. Back saves the draft and asks the daemon to name an Untitled task
(`task.draft.title`, the native window's path too). Send and Stop record `ui.interaction.started`
through `diagnostics.record` with an actionID their bridge requests carry, and draft writes record
`composer.draft` with the `writeRevision` the store's write repeats.

With no provider installed, the provider menu is the Install AI provider button and the model
picker is hidden; otherwise missing providers are Add entries below the installed ones. Each runs
`providers.install` (a 10-minute limit), shows a failure as "Couldn't install <product>: …" above
the box, and switches the task to the installed provider. An unstarted conversation on a missing
provider moves to an installed one without changing the saved default
(`loadProviderInstallStatuses(adoptInstalledProvider:)`).

Not yet ported: the composer in the standalone
chat and review comments sent with a message (Electron 10; the composer already shows the unsent
comments' chip and its Discard button). The parity matrix records what each
partial port leaves out.

## Conversation panels and parallel chats

The panels beside and over a conversation run the daemon commands the CLI runs, through
`src/main/panels.ts`, which validates what the renderer sends:

- **Todos** (`conversation/todos.ts`, `TodosOverlay.svelte`): the agent's todo list floats left of
  the transcript (TaskTodosOverlay): at most 12 rows, done ones dropping off the top, a "N more"
  row, and the transcript moving right only as far as the list needs.
- **Artifacts** (`panels/ArtifactsPanel.svelte`, `ArtifactPreview.svelte`): the declared
  deliverables' tabs in a sidebar at the right edge, which opens by itself for the first one, slides
  in and out, and keeps 326 points for the conversation. HTML previews show in a frame with no
  permissions (`sandbox=""`) under a policy that loads nothing from outside the page; links in it
  go nowhere, and nothing the window shows downloads a file. PDF (pdf.js, in a worker) and MP4
  stream from `playhouse-artifact://`, which serves only previews the daemon lists, with ranges.
  The app turns off Chromium's `IsolateSandboxedIframes`, so that frame shares the window's
  renderer process. That is a deliberate tradeoff: a frame in a process of its own held the
  pointer while the split handle dragged across it, and setting `pointer-events: none` on the
  frame as the drag starts didn't release it. The frame runs no scripts and loads nothing,
  which limits what it costs.
- **Comments** (`conversation/comments.ts`, `commentState.svelte.ts`, `CommentLayer.svelte`,
  `CommentPopover.svelte`): selecting text in a message shows the Comment / Side chat pill. A
  comment names its message, the Markdown blocks (by source line) and UTF-16 offsets of the
  selection in their shown text, as natively. Unsent comments save with the draft
  (`task comments`, read back with `task comments <id> list`), show as the composer's chip, and
  color their text orange (the CSS Custom Highlight API, so the rendered Markdown is untouched).
  Sent ones are rebuilt from the message that carried them, and a reply's
  `:playhouse-annotation{index="N"}` markers become numbered labels whose hover card shows the
  comment. `commentPrompt` builds the envelope the composer sends (wired with the Electron 09
  composer); clicking commented or side-chatted text reopens it.
- **Side chats** (`SideChatBubble.svelte`): a read-only fork of the task's conversation about the
  selection, streamed over IPC (`conversation side-chat`). Its runs live in the comment state, so a
  reply keeps coming after the bubble closes and colors its text purple.
- **Standalone chat** (`shell/ChatPanel.svelte`, `shell/chat/`): the board reserves the chat's
  width, which its right border drags between 320 points and what the screen leaves the board
  (kept in `localStorage`). The daemon doesn't stream a chat's turns, so while one runs the
  transcript reads its newest page about once a second (the native `followHistory`); a turn's
  `chat page read` shows as a "Recalling <title>" line (`ChatPageRecallRow.svelte`), and a turn
  sent with New page sits under the page it started while it runs. Each page's first message has a separator (Recall on earlier pages), from
  `chat page turns`; the page labels beside the transcript (`PageAnchors.svelte`) fold into a
  handle unless locked (kept in `localStorage`), read the newest ten and older ones ten at a time,
  search by title, and jump to a page by reading only its window (`conversation history --page`,
  then `--after` as the reader scrolls), with Latest and Jump to bottom returning. The New page
  plus, the New page and Recalling chips sit above the composer. The chat's composer sends, steers
  and stops through the task composer's `ComposerState` (Return sends; a send carries the
  Recalling chips as `contextPages` and New page as `newPage`), its Stop shows while a turn runs or
  a question waits (Send takes its place once the draft has text, except while a question waits),
  and the agent's question form is the transcript's last row, as in a task's conversation.
- **Parallel pages** (`shell/chat/ParallelBubbles.svelte`, `bubbles.svelte.ts`): Send in parallel
  asks on a new page in a bubble beside the chat (`chat bubble send`), which answers, opens in a
  panel, and closes back into the chat at its placeholder (`chat bubble close`), which can't happen
  while it is still answering.

## Repositories, worktrees and pull requests

`shell/repositories/model.ts` builds the task header's repository chips (RepositoryChipsView: a
chip per repository with its active worktree's badge, the remove button, the `+N` overflow
popover past three chips, the linked pull request numbers and the Add repository button,
Command-Shift-R), the Add repository picker (recent repositories, the default parent folder's
suggestions, search, keyboard navigation, Replace and Add) and the worktree settings popover
(the worktree menu, branch, Branch From and merge target fields, Remove worktree and Add
worktree) as atom trees; `shell/repositories/RepositoryChips.svelte` holds their state. Every
change goes through the daemon's `task repository` operations, the CLI's, through one validated
`workspace` IPC call (`workspaceRequest` in `src/main/bridge.ts`). The picker adds a repository
with `task repository select`, the shared `WorkspaceManager.selectRepositories` the native picker
also calls: it stays pending without touching Git until the next turn, and the selection is
remembered for the next New Task, which restores it (only folders that are still Git
repositories) when it opens. The native workspace roots editor sheet is never presented, so roots
stay a CLI operation (`task roots set`).

The board card's pull request row (`shell/board/pullRequests.ts` and
`pullRequestState.svelte.ts`) shows the pull request mode pill (Manual, PR, Green, Merge; on a
Backlog card it sits on the time row while the pointer is over the card), Create PR, the
probed pull request links colored by health (`task pr status --shared`, when the card appears,
when its links change, on window focus with a three second cooldown and every three minutes
while a check is pending) and Complete for merged pull requests. The daemon's
`PullRequestModeService` acts on the chosen mode; the app sends it `app.launched` and
`app.focus` (`plugin.event`). The header and the Done archive show the task's linked pull
requests, including links by URL without a worktree.

## Task sidebar, terminal and diff

The task sidebar (`shell/TaskView.svelte`) holds the Changes section and, at its bottom, the
command row: Skills and the terminal button (Control-`). Hiding the sidebar to its 38-point rail
and the terminal's dragged width are saved in `electron-preferences.json` (`taskSidebarCollapsed`,
`terminalPanelWidth`): the Electron app's own preferences, named after the native defaults but not
shared with the native app, unlike the Changes section's collapsed state, which the daemon keeps.

`shell/changes/model.ts` builds the Changes section as an atom tree, ported from the built-in
ChangesPlugin: the header with its collapse chevron, pending count and Refresh, the loading,
error, empty, merge in progress and too many changes (over 1,000 files) notices, and the folded
Viewed section above Changes, grouped by repository, with Mark viewed, Mark all as viewed and
Mark unviewed. `shell/changes/ChangesSection.svelte` reads the list through the daemon's
`task changes` operations, the CLI's, keeps what it shows while a refresh runs, and saves the
collapsed section as the `changes` plugin's `collapsed` state, shared with the native app. The
view rescans whenever main's workspace watcher (`src/main/watch.ts`: the task's folders and each
linked worktree's Git directory, debounced 250 ms, as WorkspaceChangeWatcher) reports a change.

`shell/diff/DiffOverlay.svelte` is the file diff over the conversation: its header names the
file, its repository and the baseline (since the branch base, or since last viewed), the editor
it rendered in and the highlighted change count; Escape closes it. Monaco 0.55.1, the version the
native bundle pins, loads lazily: `shell/diff/editor.ts` is its own chunk, imported on the first
diff, and `shell/diff/monaco.ts` keeps that one editor for the window, so later diffs swap its
models ("Editor 1 reused"). It has syntax definitions for every basic language and JSON's
worker, as natively. A binary or non-UTF-8 file shows the daemon's message instead.

The terminal's shells run in the main process through node-pty (`src/main/terminal.ts`), never
in a renderer: one per created repository worktree, started from the daemon's `task terminal`
launch (the login shell with `-l`, `TERM=xterm-256color` and `PLAYHOUSE_TASK_ID`, in that
worktree). `shell/terminal/session.svelte.ts` draws each with xterm.js in macOS Terminal's Clear
Dark and Clear Light colors (`shell/terminal/theme.ts`), following the app's appearance; keys and
sizes go to main, output comes back over `terminal` events. Hiding the panel keeps the shells and
their screens; leaving the task's conversation, closing the window or quitting ends them. A task
with several worktrees opens a split, one pane per worktree with its repository's name; an exited
shell offers Restart in its pane, and a launch the daemon refuses (a missing worktree) shows its
error with Try Again. Command-C copies the selection (Control-Shift-C on Linux). node-pty ships
macOS prebuilds; on Linux it builds from source, which the Linux bundle has to do once Linux runs
resume. The packaged app unpacks it from the asar.

## Settings

Settings looks as each native app shows it. On macOS, Settings… (Cmd-,) opens one window of its own
over the board, which stays live (`openSettings` in `src/main/index.ts`, `shell/SettingsWindow.svelte`):
the tab's title and an 88-point tab toolbar over a 420-point form, 560 points wide for General and 640
for System Prompts, over the system's window material. It reopens where it was left
(`settingsPosition`), Command-W closes it, and its first control has the focus when macOS's Keyboard
navigation is on. The Theme pop-up opens the system's menu over itself (`atomState.popUpMenu`). On
Linux, Settings is a page over the board with Back (Escape) and the title. `shell/SettingsPage.svelte`
draws both, with WorkspaceSettingsView's General and System Prompts tabs, which `shell/settings/model.ts`
builds from atoms (`workspace-settings-tab-<id>`). General is a grouped form (Stack `layout: "form"`
and `"section"`): Theme, status sounds, prompt suggestions, the token and CPU usage maxima, context
compaction and the Suggestions from folder with Choose…/Change…, Clear and the unavailable-folder
warning. System Prompts shows each prompt in an editor with its Custom or Default status, Reset to
Default and Save. Every value goes through the daemon's `settings.*` commands, the CLI's, through
`generalSettings`, `systemPrompts` and `changeSetting` (checked in `src/main/settings.ts`). While
Settings shows, it rereads them every half second, as the native view polls, so a CLI change shows
at once and a draft being edited is kept. Return saves a number field, and a refusal raises the
native alert. Choosing a theme refetches the app's settings, which repaints every window. The
Choose… panel is the system's (titled Suggestions from, with Use This Folder). The
General tab ends with Updates. The Suggestions from prompt (at launch, and for a
send or schedule without a folder) isn't ported yet; New Task and the composer work without a
folder, and the picker's Change… opens the system folder panel, then reopens on the new folder.

## Linux desktop themes

GTK 3 draws Electron's hover hints, folder dialogs and text menus on Linux, from the theme the
desktop names. `main/gtk-theme.ts` pins GTK's built-in theme instead (through `GTK_THEME`, unless the
user set it), in the appearance last saved in `electron-preferences.json`. GTK keeps that variant
until the app restarts. Terminals and apps opened from Playhouse don't get the variable: open
links and files through `openOnDesktop`.

## Installed plugins

The macOS application menu and Linux title bar share the Plugins menu built in
`main/plugins-ipc.ts`. The Linux title bar draws its rows with the app's own `MenuContent` and
runs the chosen one by ID. Add Plugin mode places the creation controls in the board,
task and chat. The editor uses the daemon's authoring sessions, draft preview,
publish, discard and restore operations. Reload Plugins runs `plugin.refresh`.
The registry compares script digests as well as versions so editing an entry file
replaces its running instance. Changes to saved state update props in place.

Each mounted surface subscribes to a Swift `PluginRuntime` through the daemon.
The renderer draws committed trees with the atom registry. It returns control
events and answers window actions for that placement. Swift checks host permissions
and handles storage, network and bridge calls. A handler error appears in its own
surface. Subscribers close on unmount, with a short retention period for inline
surfaces moving between the conversation sidebar and rail. Slash commands use
the same command manager as the CLI. Each interactive confirmation resumes the
pending handler once.

## Skills, Rules & MCP

`shell/SkillsPage.svelte` is TaskConversationComposerView's modal card: 403 points wide, at most
760 tall, over a backdrop that makes the conversation inert. The task sidebar's Skills button
(`open-skills-button`) or Shift-Command-K opens it. Its header comes from `skills/gallery.ts`'s
`header`, the page's icon, then Skills | Rules | MCP (`skills-kind-picker`) and the close button.
It shows one of three sections, each with its own atom trees built from shared helpers (search
field, anchor bar, group header, card, badge):

- `skills/SkillsSection.svelte`, with `gallery.ts` and SkillsPageModel ported as `model.ts`. This
  is the same tree the catalog's SkillsPage.js draws.
- `skills/RulesSection.svelte`, with `rules.ts`.
- `skills/McpSection.svelte`, with `mcp.ts`.

Each section reads the task's catalog through the daemon's `skills.*`, `rules.*` and `mcp.*`
commands, the ones the CLI runs. They go through `window.playhouse.skills`, and
`src/main/skills.ts` checks every command and argument against a whitelist. File skills are
listed first; Claude Code's built-ins follow from the provider session.

Rows show hover hints (Popover `hover`), provider marks, flags and an actions menu. They cover:

- Use, Enable or Disable, Edit…, and Reveal in Finder (`skills-reveal`).
- The moves between repository, global and private.
- Make Available Outside Playhouse… and Remove Outside Link.
- Delete…, which confirms through `Alert.svelte`.

A press and hold starts selecting several skills; Fix and Delete then act on the selection.

The editor and New panels slide up over the page (`skills/PanelLayer.svelte`). They put the
document's text in a plain text area (`DocumentEditor.svelte`), reached through the stable
`editor` slot, and offer an Edit | Preview picker (Markdown with a frontmatter table) and
Command-S. Escape closes an open panel first, then ends a selection, then closes the page; an
open alert or menu takes its own Escape.

Fix with Agent creates the task through `*.fix`. The page leaves the task's prompt in
`skills/fixPrompts.ts` and opens the task, whose composer sends that prompt once its empty
conversation shows. Use puts the skill's command at the start of the composer's draft
(`Composer.useSkill`).

MCP sign-in status streams each provider's answer as it arrives (`mcpStatus`, the daemon's
`mcp.status` with `progress`). In standalone chat, the composer opens the same gallery over the board
beside the main sidebar. Use inserts the token into the chat draft. A main sidebar page
can also toggle a companion using the standalone transcript, page history and composer.
The companion closes with its page and accepts card text drops into the unsent draft.

## Agents info

The board sidebar's Agents info section (`shell/agents/`) mirrors AgentsInfoView. `main/agents.ts`
checks the daemon's `usage.get`, `usage.subscribe`, `usage.login` and `usage.switch-account` and
the `agents-info` plugin state, and accepts only claude, codex and opencode as providers. Main
reads the saved usage at launch and refreshes every account once per launch. The usage watch
reconnects with backoff from 200 ms to 5 s and sends every report to every window. A report older
than the latest by `generatedAt` is dropped, because reads and the watch use separate connections.
As BoardSidebarLaunch does, a window waits up to 1.5 s for that read before it builds the board, so
the agent blocks appear in its first frame (`board-sidebar-bottom` has `data-shown-sections` and
`data-usage-shown`). `model.ts` ports AgentsInfoModel: effective resets, the 80% warning, the
"Updated … ago" line and the switch confirmation while a task for that provider runs. It builds
the atom tree with stable keyed IDs. A browser sign-in URL opens through `shell.openExternal`.
Middle truncation lives in `AtomText`: it measures the text in the page, keeps the full string as
its text and puts the shortened one in `data-shown-text`.

## Token Stats, raw input and usage indicators

`shell/usage/tokenStats.ts` builds the Token Stats modal (TokenStatsView) as an atom tree: the
Overview headline figures, the per-tool rollup and per-turn rows, and the token map's Wasters,
Tools & MCP and Overhead sections. `TokenStatsSheet.svelte` rereads it every two seconds, or once
for a single turn. `TokenStatsHost.svelte` registers the opener used by the card's context menu,
the card's counter and the transcript's turn counters (`conversation/tokenStats.ts`).
`shell/usage/rawInput.ts` and `RawInputSheet.svelte` build the raw input sheet (RawInputViews): the
final transcript, everything sent, and a single request with its usage and its exact or
reconstructed label. Rows and an item's text load in pages as the lists scroll. A request exports
as text or JSON, to the clipboard or to a file opened in the editor. Every read goes through
validated IPC (`src/main/usage.ts`, `usage-ipc.ts`) to the daemon's `task token-usage`,
`token-waste`, `raw-input`, `raw-input-text` and `raw-input-export`. A development profile names
the provider session folders from `CODEX_HOME` and `PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR`, as the native
DaemonClient does. The board card shows a compact counter of total tokens sent, read from the task
record's `tokenCounter` (`TaskTokenCounterRecord` in BridgeCore) and colored against
`tokenUsageColorMax`. It also shows a leading-edge CPU bar fed by the daemon's
`conversation.cpuUsage.subscribe` stream and colored against `cpuUsageColorMax`. The window
rereads both maxima on board changes, on focus, and every three seconds while it shows. Follow-ups:
a daemon settings watch (like `usage.subscribe`) would replace Settings' half-second and
the cards' three-second rereads, and Token Stats could cache its token map by the session files'
size and modification time (natively too); the agent and heatmap formatting ported from
AgentsInfoModel and TaskItemModel could move into the daemon's records, as the card counter did.

A task that hits a provider's usage limit shows the daemon's status message in its header (for
example "Usage limit reached. Continues automatically at 21:26.") in the Blocked color. `schedule
tick` sends Playhouse's automatic continue, which the transcript shows as an automatic message
from Playhouse while the composer keeps the draft. A continue that can't start shows its failure
the same way. The composer's Install AI provider menu installs a missing provider through the daemon's
`providers.list` and `providers.install` (see Composer).
MCP server management lives on the Skills, Rules & MCP page and is ported with it (Electron 13).

## Monitors and desktop integration

`shell/monitors/` ports `MonitorsSidebar.swift` and `MonitorEditor.swift` with their identifiers:
the sidebar's Monitors entry and its unread count, the popover's rows (state dot, last run,
error, unread capsule, More actions), the editor sheet (interval or app-event trigger with the
event picker, Bash or Prompt action with the provider and the composer's model picker under the
`monitor-` prefix, options), the removal confirmation and the notification history, which marks
read only what it loaded. Every change goes through the daemon's MonitorManager (`monitor …`
operations, `src/main/monitors.ts` validates them). The window never polls: main subscribes once
with `events.subscribe {monitorChanges: true, domainEvents: false}`, the daemon's monitor change
signal without the domain events the store watch already hears, and the renderer reads the list
again only on its `monitors-changed` event.

Background work stays in the daemon and its login item (the scheduler agent), as natively, so a
running Electron window adds no second scheduler, monitor runner or status sound. The native board
registers the login item when it shows; the daemon also rechecks it after each schedule and
monitor change, so a schedule set from this window runs while the app is closed. The packaged macOS app
ships the agent's LaunchAgent plist (`electron-builder.cjs` runs `scripts/write-scheduler-agent.py`, as the
native build does); development builds have no bundle to register it from. The popover
reads `schedule agent` and, while macOS waits for the user to allow the login item, shows the
native notice with Open Settings (Login Items). The Scheduled Tasks popover's copy of that notice
comes from its plugin's `schedules.needsLoginItemsApproval` prop, with the plugin sidebar's port. The app holds a single-instance lock: a second
launch quits and brings the existing board back (restored, shown and focused), and the Dock icon
reopens a board when none is open. Native Playhouse registers no URL scheme and posts no system
notifications, so neither does Electron; Check for Updates is in the app menu (see "Packaging
and updates") and the Status sounds setting is in Settings (see Settings).

## Design system and atoms

`src/renderer/design` holds the shared look: `tokens.css` (semantic colors with `light-dark()`
pairs taken from the native appearance, text styles, spacing, radii, the focus ring and motion
durations), `theme.ts` (System, Light and Dark set `data-theme` and `color-scheme`; the saved
appearance comes from the settings manager), `fonts.css` and `typography.ts` (SF on macOS; Inter
and JetBrains Mono with the native tracking on Linux), `icons.ts` and `PHIcon.svelte` (a
`PHIcon` name is an SF Symbol: macOS draws the system symbol through the main process, Linux
the bundled `Playhouse/Resources/LinuxIcons` glyph at the native frame), `motion.ts` (every
animation honors Reduce Motion) and `selection.ts` (Select All scoped like AppKit).

`src/renderer/atoms` draws every plugin atom (`Atom<Type>.svelte`, found by `registry.ts`) from
the tree the daemon's plugin runtime renders; overlays and controls build on Bits UI. Plugins ▸
Plugin Catalog opens the atom pages (the native catalog's JavaScript pages running live
through `plugin.surface.subscribe`; snapshot capture uses `plugin render`), and Debug ▸ Highlight Native Atoms outlines each atom as a container (orange)
or a leaf (green), persisted in the profile's `electron-preferences.json`.

`capture-atoms.mjs <output>` captures every fixture of `scripts/atom-snapshots/catalog-fixtures.json`
on the native snapshot canvas (`#snapshot`); the runners call it with `--atoms`
(`scripts/test-ui-tart.sh --electron --atoms`, `scripts/test-linux-remote.sh electron <output> --atoms`)
and `parity/compare.py` compares the captures with the macOS references.

## Isolation

Development creates a DEBUG test identity per profile. It uses a
checkout-specific temporary folder by default. Set
`PLAYHOUSE_ELECTRON_PROFILE` to a private directory under the system
temporary directory for another development profile. Swift enforces the
temporary-directory restriction. Profiles include Chromium state, a
separate Swift store, preferences, managed worktrees and a socket derived
from the bridge service name.

For packaging, point `PLAYHOUSE_BIN` at production binaries and run
`pnpm run pack` for an unpacked build or
`pnpm build && pnpm exec electron-builder --config electron-builder.cjs`
for the configured platform target (see "Packaging and updates"). The
packaged app ignores the development overrides. macOS uses the Swift
worktree identity `we1ec700000000001` under Playhouse/Worktrees. Linux
sets XDG_DATA_HOME to the app's dedicated Playhouse Electron folder.

## Packaging and updates

`electron-builder.cjs` bundles the Swift CLI and daemon from `PLAYHOUSE_BIN` (beside the
executable in `Contents/MacOS` on macOS, in `resources/bin` on Linux), the daemon's plugin
runtime (`Resources/PluginRuntime`) and node-pty's addon and spawn helper (unpacked from the
asar). The environment picks the build: `PLAYHOUSE_VERSION` and `PLAYHOUSE_BUILD_NUMBER`,
`PLAYHOUSE_GIT_COMMIT`, `PLAYHOUSE_RELEASE_CHANNEL=stable` for a release, the signing
certificate in `PLAYHOUSE_ELECTRON_SIGNING_IDENTITY` (ad hoc otherwise) and
`PLAYHOUSE_ELECTRON_TEST_ID` for a test build. It uses the installed `electron` runtime and
node-pty's prebuilds, so packaging downloads and compiles nothing.

The bundle is `Playhouse Electron.app` (`com.playhouse.electron`, the `playhouse-electron`
package on Linux) and names itself Playhouse in the menu bar. It installs beside the native
`Playhouse.app` and never replaces it: its own bundle identifier, its own data folder (the
worktree identity above, so an existing native store is never opened or migrated by it) and its
own release feed. `PlayhouseReleaseFeedAsset` in its Info.plist names `playhouse-electron-release.json`,
which the daemon's UpdateManager reads instead of `playhouse-release.json`, so neither app is
offered the other's archive. `scripts/release.sh --electron` packages it around the same signed
Release CLI and daemon, checks it with its own `update verify-bundle`, and attaches
`Playhouse-Electron-<version>.zip` and its signed manifest to the same GitHub release;
`scripts/install-release.sh --electron` installs it.

Updates stay the daemon's: `src/main/updates.ts` is the native UpdateController's loop over the
same bridge commands (`update launched`, a launch check at every start, the hourly automatic
check, `update download` with its progress, `update install` once agents are idle or right away
for Restart now, and following the installer through `update status`), and `bridge.ts`
`update()` sends a request refused as `daemon_exiting`, or one that finds no daemon while the
installer swaps the bundle, again to the next daemon. Main sends each window the state; the
title bar's update button and notice (`shell/updates/UpdatePill.svelte`, with What's new),
Settings → Updates and, on Linux, the status bar under the title bar are built from atoms in
`shell/updates/model.ts` with the native identifiers and texts. Check for Updates… in the app
menu is enabled only on a release build that can check. The installer asks the running app to
quit through the `com.playhouse.app.update.quit` notification naming its bundle (or SIGTERM on
Linux); main quits on it, and the installer reopens the new version on the same data folder and
bridge service. A test build (`PLAYHOUSE_ELECTRON_TEST_ID` with `.e2e.`) also keeps a test's
profile, bridge service and socket, and opens the debugging port in
`PLAYHOUSE_E2E_REMOTE_DEBUGGING_PORT`, so a test can drive the copy the installer reopened.

The update cases (`tests/updates.spec.ts`, `tests/updates-own-app.spec.ts`) build that test
build once per input digest (`tests/support/updates.ts`), install a stable 0.1.0 copy of it with
`scripts/make-update-fixture.py` and serve its signed 0.2.0 feed with
`scripts/serve-update-feed.py`.

On Linux the release is the arm64 `playhouse-electron` Debian package (electron-builder's own
Linux target is only an AppImage, which is not an update channel), built by
`scripts/package-linux.sh --electron` (`scripts/linux/build-electron-deb.sh`, from the inputs
`scripts/linux/electron-deb-inputs.sh` prepares on the Mac: Electron's checksum-verified
linux-arm64 runtime, its Node headers for node-pty's addon, and `out/`). It installs in
`/usr/lib/playhouse-electron` beside the native `/usr/lib/playhouse`, with the CLI, daemon and
`playhouse-package-installer` in `resources/bin` and its own polkit action
(`com.playhouse.electron.update`). The daemon tells the two packages apart by the folder it runs
from (`LinuxPackageRelease.Package`), so each reads its own manifest
(`playhouse-electron-linux-release.json` and `playhouse-linux-release.json`), accepts only its own
archive name and package, and stages in its own root cache. The window plays the GTK app's
LinuxUpdateController part (`src/main/linux-package.ts`): `update launched` names its main process
(`desktopProcessID`), so the installer can quit it with SIGTERM and reopen it, and answers the
installer's `PLAYHOUSE_UPDATE_HEALTH_MARKER` with the version that opened; when the daemon queues
an install, the window starts its polkit authorization from its own session with
`playhouse-cli update start-pending`. `scripts/test-linux-electron-update-docker.sh` (with the
fixtures `scripts/build-linux-update-fixtures.sh --electron` builds) installs the 0.1.10 package in
native arm64 Docker, updates it from the window's Update button to 0.1.11 through pkexec and APT
with a task kept across the update, and rolls a 0.1.12 whose app cannot start back to 0.1.11.

## Recovery and verification

Main uses CLI status for Swift's startup lock and binary replacement
checks. Requests use v1 length-prefixed JSON, one connection per request.
A dropped subscription triggers another startup check and subscription
with bounded backoff. The event stream has no replay cursor. Each window
invalidates its TanStack Query snapshot on events and reconnect, with
15-second refresh for missed events. Writes are never automatically replayed.

`pnpm test` runs the wire tests and the Playwright parity suite
(`pnpm test:ui`, `tests/*.spec.ts`). Each Playwright test is named with
its shared contract case ID and opens its own isolated profile with a
real store and daemon; select cases with `pnpm test:ui --grep <case-id>`.
On macOS each launch first moves the system cursor into the menu bar,
because a window another worker opens under the real cursor gets real
pointer moves that would undo a case's hover. Run the suite in the Tart
VM; on your own Mac the pointer jumps at every launch.
The Electron portion of
`test_worktree_app_profiles_isolate_identity_and_store` runs two
concurrent temporary profiles and checks sandbox settings, independent
navigation, draft persistence, CLI changes, daemon replacement and
diagnostics. The original CLI case covers the native launcher and
primary/linked checkout rules. The native suites remain the reference;
`parity/README.md` describes the parity matrix, the shared screen
fixtures and the pixel comparison with the native references.

Linux runs are paused until the macOS migration is done (see "Linux tests are paused" in
`AGENTS.md`): run the suite in Tart only. The Linux commands below are for when they resume.
Run the suite in Tart on macOS and on the shared Linux runner with
fresh output directories:

```sh
PLAYHOUSE_UI_SCREEN_WIDTH=1920 PLAYHOUSE_UI_SCREEN_HEIGHT=1200 \
  scripts/test-ui-tart.sh --electron [--case ID]
scripts/test-linux-remote.sh electron /tmp/electron-results [--case ID]
```

The Linux runner builds the Swift binaries and node-pty addon offline. On the Mac,
`scripts/linux/electron-bundle.sh` runs `pnpm check` and `pnpm build` and sends the built `out/`
with every run. It also prepares a dependencies archive (`node_modules` plus the
checksum-verified Electron Linux x64 runtime and Node headers), cached in `~/Library/Caches/Playhouse/electron-linux`
by lockfile and installed in a staging directory from the lockfile alone. The runner keeps
that archive by content digest, so it is uploaded only when its contents change. The app
archive is byte-stable, so an unchanged rerun transfers nothing for either archive.
Node, the libraries Electron loads, and PulseAudio (so status sounds are recorded as played
at volume 0) come from the runner image.
