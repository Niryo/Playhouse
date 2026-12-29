# Whole-screen pixel comparisons

Run the focused GTK capture case on the remote runner's private virtual screen
(Xvfb 1920 × 1200 at scale 1 with Openbox; see
[the runner guide](../../docs/linux-remote-runner.md#virtual-screen-for-gtk-ui-and-screen-comparisons))
and compare it with the checked-in Tart references:

```sh
scripts/test-linux-remote.sh screens /tmp/playhouse-screen-comparison
```

Open `comparison/report.html` inside the output directory. It groups the
fixtures by screen: a summary lists each screen's mean and largest share of
changed pixels, and each screen's table lists its fixtures, most changed first,
with their changed-pixel percentages, both capture sizes, and the macOS, Linux
and difference images. `comparison/report.md` has the same tables. *Changed*
counts every pixel where any channel differs, so a background one level off or a
dimmed backdrop reads as nearly 100%; *Visibly changed* counts only pixels that
differ by more than 16 levels in a channel, which follows layout, text and
color differences a reader would see. Each fixture
also has a `side-by-side.png` with macOS on the left and Linux on the right.
The runner selects only the capture case in `fixtures.json`. CI does not run
these comparisons.

The case uses the same committed repository fixture and board data on both
platforms. It captures a 1680 × 900 app window. The board, both conversation
screens, Settings, its folder chooser and Theme menu, the repository popover
and the Skills page are captured in dark and light appearance. The Settings
window and folder chooser on macOS, and their GTK counterparts, are shown in
front of the app window.

Then, in dark appearance only, both platforms seed the same board (a task in
every column, an open epic, two labels and long titles, in the order the macOS
and GTK `captureScreenFixtures` helpers share) and capture every other screen,
modal and menu: the busy board, the Done archive, the Scheduled Tasks popover
empty and with two schedules, the Monitors popover, the Rename and Labels
sheets, the Add to Epic picker, the Token Stats modal, New Task, a Claude
transcript's pending question and, once it is answered, the transcript from its
first message (a markdown answer with inline tool calls), a running turn with its Stop button, and the Skills page's
Rules and MCP tabs.

`board-fixture.json` records that shared board (titles, statuses, labels, the epic and the
schedules, in seeding order) for the Electron port, which seeds it from there;
`scripts/check-electron-parity.py` fails when a string in it is missing from either native case.

## Window and element crops

A fixture's `crop` says what its image holds:

- `window` (the default): the 1680 × 900 app window and whatever is presented
  over it. Both images must have that size.
- `element`: one element, menu, popover or tooltip at the size the platform
  lays it out, without the window chrome. `element` records the accessibility
  identifier both captures locate it by (`<id>` stands for a seeded task's
  ID); for a menu, picker or tooltip, the crop is the menu, popover or tooltip
  that holds that element, and for the Plugin Catalog it is the catalog's
  window on macOS and the main window on GTK. Use it for a
  button, a menu row or an icon, and for presentations outside the window,
  such as the macOS menu bar's Plugins and Debug menus, which GTK opens from
  its app bar. The two crops can differ in size; the comparison places both at
  the top left of one canvas, and the area only one of them covers counts as
  changed. The report shows both sizes.

Missing captures, blank GTK captures, and window captures with mismatched
dimensions fail even in advisory mode.

Refresh the references from a successful focused run in Tart:

```sh
PLAYHOUSE_UI_SCREEN_WIDTH=1920 PLAYHOUSE_UI_SCREEN_HEIGHT=1200 \
  scripts/test-ui-tart.sh --case test_whole_screen_appearance
python3 scripts/screen-snapshots/screens.py export \
  /path/to/Playhouse-UI-batch-01.xcresult scripts/screen-snapshots/macos
```

The exporter requires Pillow. It normalizes a 2× Tart capture to one pixel
per layout point, scaling element crops by the same factor as the window
captures, and rejects window captures of other sizes. Review the pairs before
committing updated reference PNGs.

## Baselines

`screen-scheduled-popover-dark` and `screen-monitors-popover-dark` come from the same focused Tart run on
2026-12-29 after a repeating schedule left its epic on the board and the next run read on the 24-hour clock
(17:15, once 05:15). The guest's display was at 1x for it; Electron captures taken at 1x and at 2x both pass
against them. The other macOS references come from the focused Tart
`test_whole_screen_appearance` run on master `8bf538e8` (2026-12-29, guest clock in UTC) with a
1920 × 1200 guest display, refreshed so their dates match the Electron captures measured the same
day, and because a Backlog card's pull request mode pill now shows only while the pointer is over
the card (`d3b62e78`, #594, merged after the previous references). Apart from the pill, dates, times, the folder chooser's file list and what lies under the menu bar's
menus, they differ from the previous ones by at most 0.3% of pixels. Those came
from the same run on the Backlog pull request mode preset change
(on master `8b222a0b`) with a 1920 × 1200 guest display, refreshed because a Backlog card
in a repository now shows the pull request mode pill on its time row, before the Send arrow
(`Review import performance` on the board, so the board, busy board and captures drawn over
the board moved). Before that they came
from the same focused run on master `6c382ea5` with a 1920 × 1200
guest display. The exporter normalized all 48 captures. The refresh includes
the logo introduced in `1ee921d7`, which the previous references predated.
The board's `BoardBranding` passes `PlayhouseLogo` to `AtomIcon`. macOS's
`PHImage` resolves that asset from its catalog, and GTK's `PHGtkAssetIcon`
loads the SVG staged from the same catalog entry. This was a stale reference
(category e). It affected the board in both appearances, the busy board, and
captures with the board visible behind a menu, popover, or sheet.

The earlier remote Xvfb `scripts/test-linux-remote.sh screens` run on `c9e2609a`
passed all 43 gated comparisons and returned five advisory pairs with the
then-refreshed references. The busy-board pair measured 4.40% visibly changed at
the existing 6% limit. No tolerance changed in this refresh.

As a control, the `6c382ea5` Tart references also pass all 43 gates against
those saved Xvfb captures, with five advisory pairs and 4.36% visibly changed
on the busy board.

On `6c382ea5` the remote screens runner moved to the dedicated home X11 desktop;
it has since moved back to the virtual screen, and the real seat is reached with
`desktop-screens`. On that desktop run, the focused case captured the busy board
with the shared logo and then stopped at the Plugins menu pixel assertion. The scan located the first ink of the
Pull requests icon at x=24 and the title at x=44 from the popup crop's left
edge. The expected ranges are 12–22 and 32–44. That assertion measures from
the GTK popup surface bounds and includes its shadow margin. The run stopped
before saving that popup, so the respective contributions of surface margin
and glyph placement are unconfirmed.

The desktop run also exposed a window geometry difference (category e).
The GTK fixture asks `xdotool` for a 1680 × 900 X window, then its capture
helper removes the compositor's `_GTK_FRAME_EXTENTS`. The resulting crops
were 1652 × 871 or 1657 × 871, including the board, Settings and conversation
screens. Tart sets and captures a 1680 × 900 app window. The native run
therefore provides partial visual evidence and cannot establish the full
48-pair comparison at the current fixture geometry.

Every fixture is gated by a measured `tolerance` except five advisory ones: the
native folder chooser (in each appearance), the macOS menu bar's Plugins and
Debug menus (drawn in the system's
light appearance over the desktop, where GTK draws them from its app bar), and the
Plugin Catalog, a window of its own on macOS and a page of the main window on GTK.
A gated fixture fails when more than `maxChangedFraction` of its pixels differ by
more than `maxChannelDelta` (16 levels, so a background one level off and
anti-aliasing never count); each limit is the fixture's measured visibly changed
share plus a quarter and half a point, rounded up to half a point, which leaves
room for the date and time labels that change between runs and little else. The
`reason` of each fixture names what still differs.

The table records each fixture's changed and visibly changed pixels before and
after Linux parity 1.5 (composite layout fixes), both measured on 2026-12-13 from
the Linux run in Docker against the Tart references in this directory. The Backlog
card, Waiting Response card, Codex account and user bubble crops were added by that
task to gate its fixes directly, so they have no earlier measurement. A task that
brings a screen closer to macOS updates its rows and tightens its limit. On a
display without a compositor (the UI tests' Xvfb) a GTK menu, popover or tooltip
is square and has no shadow margin, so its crop is its own frame, as the macOS
crop is. An element crop in `tolerance` mode may also set `maxSizeDelta`, the
most pixels by which the two crops' widths and heights may differ (each
platform's font sets a menu's size); within it the crops are compared on one
canvas and the area only one covers counts against `maxChangedFraction`, and
past it the comparison fails. Window captures are 1680 × 900 on both
platforms, so only element crops list their sizes.

| Screen | Fixture | Crop | Mode | Changed before | Visibly changed before | Changed after | Visibly changed after | Size after (macOS · Linux) |
| --- | --- | --- | --- | --: | --: | --: | --: | --- |
| Board | `screen-board-dark` | window | tolerance (Δ16, ≤3%) | 20.71% | 1.93% | 18.82% | 1.82% |  |
| Board | `screen-board-light` | window | tolerance (Δ16, ≤2.5%) | 5.20% | 1.55% | 5.16% | 1.50% |  |
| Board | `screen-board-busy-dark` | window | tolerance (Δ16, ≤6%) | 37.01% | 8.05% | 27.17% | 4.32% |  |
| Board | `screen-done-archive-dark` | window | tolerance (Δ16, ≤6.5%) | 37.99% | 8.12% | 28.54% | 4.44% |  |
| Board | `screen-scheduled-popover-empty-dark` | window | tolerance (Δ16, ≤8%) | 46.63% | 9.08% | 37.19% | 5.84% |  |
| Board | `screen-scheduled-popover-dark` | window | tolerance (Δ16, ≤7%) | 42.28% | 8.25% | 33.49% | 5.08% |  |
| Board | `screen-monitors-popover-dark` | window | tolerance (Δ16, ≤6%) | 36.83% | 7.45% | 28.24% | 4.04% |  |
| Task dialogs | `screen-rename-sheet-dark` | window | tolerance (Δ16, ≤9%) | 99.97% | 14.80% | 99.93% | 6.45% |  |
| Task dialogs | `screen-labels-sheet-dark` | window | tolerance (Δ16, ≤8.5%) | 100.00% | 13.84% | 99.97% | 6.36% |  |
| Task dialogs | `screen-add-to-epic-dark` | window | tolerance (Δ16, ≤8.5%) | 100.00% | 14.22% | 99.96% | 6.13% |  |
| Task dialogs | `screen-token-stats-dark` | window | tolerance (Δ16, ≤15.5%) | 99.99% | 18.08% | 99.96% | 11.68% |  |
| Task dialogs | `screen-new-task-dark` | window | tolerance (Δ16, ≤3%) | 25.61% | 1.63% | 25.65% | 1.62% |  |
| Conversation | `screen-task-conversation-dark` | window | tolerance (Δ16, ≤2.5%) | 25.16% | 1.51% | 25.17% | 1.42% |  |
| Conversation | `screen-task-conversation-light` | window | tolerance (Δ16, ≤2%) | 3.27% | 1.05% | 3.16% | 0.96% |  |
| Conversation | `screen-repository-popover-dark` | window | tolerance (Δ16, ≤3.5%) | 31.91% | 2.27% | 31.92% | 2.18% |  |
| Conversation | `screen-repository-popover-light` | window | tolerance (Δ16, ≤3%) | 10.89% | 1.95% | 10.78% | 1.86% |  |
| Conversation | `screen-transcript-dark` | window | tolerance (Δ16, ≤6%) | 32.62% | 5.23% | 31.70% | 4.08% |  |
| Conversation | `screen-transcript-history-dark` | window | tolerance (Δ16, ≤6%) | 35.61% | 4.64% | 34.08% | 4.06% |  |
| Conversation | `screen-running-turn-dark` | window | tolerance (Δ16, ≤3.5%) | 28.71% | 3.54% | 27.63% | 2.24% |  |
| Chat | `screen-standalone-chat-dark` | window | tolerance (Δ16, ≤3.5%) | 21.51% | 2.17% | 19.62% | 2.06% |  |
| Chat | `screen-standalone-chat-light` | window | tolerance (Δ16, ≤3%) | 6.68% | 1.80% | 6.64% | 1.75% |  |
| Settings | `screen-settings-dark` | window | tolerance (Δ16, ≤13.5%) | 55.30% | 10.08% | 55.30% | 10.08% |  |
| Settings | `screen-settings-light` | window | tolerance (Δ16, ≤9.5%) | 26.86% | 7.06% | 26.86% | 7.06% |  |
| Settings | `screen-settings-folder-sheet-dark` | window | advisory | 64.47% | 33.81% | 64.47% | 33.81% |  |
| Settings | `screen-settings-folder-sheet-light` | window | advisory | 36.64% | 12.43% | 36.63% | 12.44% |  |
| Settings | `screen-theme-menu-dark` | window | tolerance (Δ16, ≤13.5%) | 55.31% | 10.31% | 55.31% | 10.31% |  |
| Settings | `screen-theme-menu-light` | window | tolerance (Δ16, ≤10%) | 27.22% | 7.24% | 27.22% | 7.24% |  |
| Pages | `screen-skills-dark` | window | tolerance (Δ16, ≤3%) | 30.25% | 1.96% | 30.25% | 1.88% |  |
| Pages | `screen-skills-light` | window | tolerance (Δ16, ≤2.5%) | 14.76% | 1.68% | 14.62% | 1.60% |  |
| Pages | `plugin-catalog-dark` | element | advisory | 100.00% | 99.77% | 100.00% | 99.77% | 1114×680 · 1680×900 |
| Pages | `screen-skills-rules-dark` | window | tolerance (Δ16, ≤3%) | 30.36% | 2.01% | 30.36% | 1.93% |  |
| Pages | `screen-skills-mcp-dark` | window | tolerance (Δ16, ≤3%) | 30.49% | 2.02% | 30.49% | 1.93% |  |
| Menus and pickers | `task-context-menu-dark` | element | tolerance (Δ16, ≤32%, ±10 px) | 97.68% | 24.92% | 97.68% | 24.92% | 126×130 · 134×132 |
| Menus and pickers | `plugins-menu-dark` | element | advisory | 99.95% | 98.20% | 99.95% | 98.20% | 416×272 · 433×269 |
| Menus and pickers | `debug-menu-dark` | element | advisory | 100.00% | 98.75% | 100.00% | 98.75% | 171×58 · 181×58 |
| Menus and pickers | `provider-picker-dark` | element | tolerance (Δ16, ≤33%, ±16 px) | 99.96% | 26.12% | 99.96% | 26.12% | 144×93 · 157×95 |
| Menus and pickers | `model-picker-dark` | element | tolerance (Δ16, ≤24%, ±12 px) | 97.01% | 19.53% | 97.01% | 19.53% | 346×202 · 338×210 |
| Menus and pickers | `chat-tooltip-dark` | element | tolerance (Δ16, ≤50%, ±40 px) | 99.95% | 40.74% | 99.95% | 40.74% | 189×18 · 222×18 |
| Elements | `element-task-card-dark` | element | tolerance (Δ16, ≤13.5%, ±7 px) | 99.71% | 10.49% | 26.91% | 10.36% | 236×96 · 236×99 |
| Elements | `element-new-task-button-dark` | element | tolerance (Δ16, ≤24%, ±9 px) | 49.87% | 39.68% | 30.59% | 18.61% | 120×30 · 125×30 |
| Elements | `element-chat-row-dark` | element | tolerance (Δ16, ≤12%, ±5 px) | 99.98% | 8.90% | 99.98% | 8.90% | 192×34 · 192×33 |
| Elements | `element-done-archive-icon-dark` | element | tolerance (Δ16, ≤11.5%, ±4 px) | 99.61% | 31.34% | 99.22% | 8.77% | 54×38 · 54×38 |
| Elements | `element-backlog-card-dark` | element | tolerance (Δ16, ≤18.5%, ±7 px) | — | — | 30.45% | 14.01% | 236×67 · 236×70 |
| Elements | `element-waiting-card-dark` | element | tolerance (Δ16, ≤19%, ±8 px) | — | — | 28.80% | 14.75% | 236×85 · 236×89 |
| Elements | `element-agents-account-dark` | element | tolerance (Δ16, ≤50.5%, ±13 px) | — | — | 100.00% | 39.83% | 122×11 · 131×11 |
| Elements | `element-user-bubble-dark` | element | tolerance (Δ16, ≤45%, ±15 px) | — | — | 44.77% | 35.23% | 620×74 · 620×63 |
| Elements | `element-menu-row-dark` | element | tolerance (Δ16, ≤30%, ±8 px) | 99.64% | 22.85% | 99.64% | 22.85% | 126×24 · 122×24 |
| Elements | `element-stop-button-dark` | element | tolerance (Δ16, ≤11%, ±4 px) | 95.01% | 8.22% | 95.01% | 8.22% | 31×31 · 31×31 |


## Differences to expect

- GTK uses a toolbar inside its main window for actions in the macOS menu bar.
  The window chrome, typography, icons, and native button colors therefore
  contribute differences across the board and both conversation screens.
  The fixture tasks are created during each run, so their date labels can
  change when the captures are taken on different days, and so can the
  Scheduled Tasks popover's next-run times.
- GTK Settings is a page of the main window, with the same General and
  System Prompts tabs and grouped rows centered at the Settings window's
  width; macOS presents them in a separate Settings window over the board.
  The Plugin Catalog is likewise a window of its own on macOS and a page of
  the main window on GTK, so its fixture is an element crop.
- The folder chooser and theme menu use native presentation on each platform.
  The chooser can follow the desktop appearance and show different filesystem
  paths even when the initial folder points to the same fixture.
- Popover placement and shadow rendering use the platform windowing system.
  The repository popover shows the same pending repository and resolved branches.
  A trailing popover such as Scheduled Tasks centers on its sidebar row on both
  platforms, so its top runs past the window's top in both window captures.
- The macOS Plugins and Debug menus are menu bar menus, drawn in the system's
  appearance over the desktop (light and translucent in Tart), while GTK draws
  them in the app's appearance from its app bar.
- The Debug menus also differ in available commands (categories a and c).
  Both show **Highlight Native Atoms**. The macOS app target also registers
  **Import Conversation…** via `DebugConversationImportMenu`, a temporary
  developer tool that opens an AppKit file picker and invokes the importer.
  `LinuxWindowTitleBar` builds its own Debug `AtomMenu` and registers only
  the highlight action. The advisory pair therefore includes a command
  difference in addition to the difference in menu presentation.
- A sheet (Rename, Labels, Add to Epic, Token Stats) dims the window it covers
  on both platforms: macOS draws its own dimming, and the GTK app dims the
  window behind a SwiftCrossUI sheet to match (`sheet-parent` in `shim.h`). The
  macOS window turns inactive under it too, so its controls lose their tint.

## GTK Backlog count measurement

The remote Xvfb run on `c9e2609a` reproduced the `GtkLabel` warning (minimum
width 11, natural width 10, `for_size=14`) during busy-board seeding with
GTK 4.22.4 and Pango 1.57.0. A
temporary GLib log writer captured the live widget and the native stack. The
label displayed `11`, had buildable ID `column-count-backlog`, and was inside
`PHGtkAtomText` and the count badge's `AtomPanel`.

`KanbanBoardView` renders `KanbanColumnView`, which feeds its count to
`KanbanColumnSection.header`. The shared header places an 11-point rounded,
semibold `AtomText` inside an `AtomPanel`. The Plugin Catalog column demo uses
the same section. On macOS the atom uses `PHText` (`SwiftUI.Text`). On GTK
`PHGtkAtomText` creates a SwiftCrossUI `Text` whose `GtkBackend.createTextView`
creates a `CustomLabel` backed by `GtkLabel`. The probed label used
word-character wrapping and tail ellipsizing, with both width-character
limits unset.

The warning occurs in the native allocation pass (`gtk_widget_allocate`),
after SwiftCrossUI has computed its layout. GTK's `gtk_label_measure` calls
`get_width_for_height` for a wrapped label. It searches for the natural width
with ellipsizing disabled, then measures the minimum with the label's
ellipsizing restored. For this count and height the two measurements are
inverted. GTK's generic size-request code logs the warning and clamps the
natural width to the minimum. This is a GTK sizing issue (category d) on the
shared text path. [GtkLabel measurement](https://github.com/GNOME/gtk/blob/4.22.4/gtk/gtklabel.c#L1277)
· [GTK size-request validation](https://github.com/GNOME/gtk/blob/4.22.4/gtk/gtksizerequest.c#L297)

The warning also occurred during busy-board seeding on master `6c382ea5`
in the dedicated `home` X11 session on seat0. That run used the GL renderer
on accelerated Intel graphics with container GTK 4.22.4 and Pango 1.57.0.
It reported the same 11 px minimum, 10 px natural width and 14 px height as
the Xvfb run. The earlier instrumented Xvfb run identified the widget and
allocation stack. This refresh leaves the badge and shared text behavior
unchanged.
