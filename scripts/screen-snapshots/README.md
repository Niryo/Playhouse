# Whole-screen pixel comparisons

Run the focused GTK capture case and compare it with the checked-in Tart references in Docker:

```sh
scripts/test-linux-core.sh --screens /tmp/playhouse-screen-comparison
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

Every fixture is advisory. The table records each fixture's changed and visibly
changed pixels, last measured on 2026-12-13 after the GTK app started drawing its icons
with its bundled glyphs (Linux parity 1.3), from the Linux run in Docker
against the Tart references in this directory. A task that brings a screen closer to macOS
updates its rows, and a task that tightens a fixture to `tolerance` records its
`maxChannelDelta` and `maxChangedFraction` in the Mode column. A GTK menu,
popover or tooltip crop includes GTK's shadow margin, which offsets its
contents from the macOS crop, so match the two crops' geometry before moving
one of those fixtures to `tolerance`. Window captures are 1680 × 900 on both
platforms, so only element crops list their sizes.

| Screen | Fixture | Crop | Mode | Changed | Visibly changed | Size (macOS · Linux) |
| --- | --- | --- | --- | --: | --: | --- |
| Board | `screen-board-dark` | window | advisory | 22.49% | 2.54% |  |
| Board | `screen-board-light` | window | advisory | 6.11% | 2.34% |  |
| Board | `screen-board-busy-dark` | window | advisory | 39.22% | 9.83% |  |
| Board | `screen-done-archive-dark` | window | advisory | 40.47% | 9.97% |  |
| Board | `screen-scheduled-popover-empty-dark` | window | advisory | 48.92% | 18.51% |  |
| Board | `screen-scheduled-popover-dark` | window | advisory | 44.87% | 15.58% |  |
| Board | `screen-monitors-popover-dark` | window | advisory | 39.38% | 9.74% |  |
| Task dialogs | `screen-rename-sheet-dark` | window | advisory | 100.00% | 14.97% |  |
| Task dialogs | `screen-labels-sheet-dark` | window | advisory | 100.00% | 14.21% |  |
| Task dialogs | `screen-add-to-epic-dark` | window | advisory | 100.00% | 14.34% |  |
| Task dialogs | `screen-token-stats-dark` | window | advisory | 100.00% | 18.26% |  |
| Task dialogs | `screen-new-task-dark` | window | advisory | 25.61% | 1.78% |  |
| Conversation | `screen-task-conversation-dark` | window | advisory | 25.16% | 1.67% |  |
| Conversation | `screen-task-conversation-light` | window | advisory | 3.67% | 1.57% |  |
| Conversation | `screen-repository-popover-dark` | window | advisory | 32.24% | 3.63% |  |
| Conversation | `screen-repository-popover-light` | window | advisory | 11.16% | 3.26% |  |
| Conversation | `screen-transcript-dark` | window | advisory | 31.17% | 4.83% |  |
| Conversation | `screen-transcript-history-dark` | window | advisory | 35.74% | 4.88% |  |
| Conversation | `screen-running-turn-dark` | window | advisory | 27.45% | 3.45% |  |
| Chat | `screen-standalone-chat-dark` | window | advisory | 23.39% | 3.13% |  |
| Chat | `screen-standalone-chat-light` | window | advisory | 7.82% | 2.93% |  |
| Settings | `screen-settings-dark` | window | advisory | 61.59% | 11.73% |  |
| Settings | `screen-settings-light` | window | advisory | 33.06% | 7.86% |  |
| Settings | `screen-settings-folder-sheet-dark` | window | advisory | 68.94% | 35.30% |  |
| Settings | `screen-settings-folder-sheet-light` | window | advisory | 42.75% | 14.13% |  |
| Settings | `screen-theme-menu-dark` | window | advisory | 61.63% | 11.91% |  |
| Settings | `screen-theme-menu-light` | window | advisory | 33.34% | 8.20% |  |
| Pages | `screen-skills-dark` | window | advisory | 31.54% | 2.60% |  |
| Pages | `screen-skills-light` | window | advisory | 16.29% | 3.87% |  |
| Pages | `plugin-catalog-dark` | element | advisory | 100.00% | 99.91% | 1114×680 · 1680×900 |
| Pages | `screen-skills-rules-dark` | window | advisory | 31.67% | 2.68% |  |
| Pages | `screen-skills-mcp-dark` | window | advisory | 31.87% | 2.80% |  |
| Menus and pickers | `task-context-menu-dark` | element | advisory | 99.94% | 51.79% | 126×130 · 126×188 |
| Menus and pickers | `plugins-menu-dark` | element | advisory | 100.00% | 98.38% | 416×272 · 416×387 |
| Menus and pickers | `debug-menu-dark` | element | advisory | 100.00% | 98.75% | 171×58 · 196×76 |
| Menus and pickers | `provider-picker-dark` | element | advisory | 100.00% | 60.30% | 144×93 · 157×145 |
| Menus and pickers | `model-picker-dark` | element | advisory | 99.68% | 77.03% | 346×202 · 344×216 |
| Menus and pickers | `chat-tooltip-dark` | element | advisory | 100.00% | 99.15% | 189×18 · 235×31 |
| Elements | `element-task-card-dark` | element | advisory | 99.71% | 10.49% | 236×96 · 236×99 |
| Elements | `element-new-task-button-dark` | element | advisory | 99.20% | 99.09% | 120×30 · 124×24 |
| Elements | `element-chat-row-dark` | element | advisory | 99.98% | 8.90% | 192×34 · 192×33 |
| Elements | `element-done-archive-icon-dark` | element | advisory | 99.61% | 31.34% | 54×38 · 54×30 |
| Elements | `element-menu-row-dark` | element | advisory | 95.77% | 47.78% | 126×24 · 108×34 |
| Elements | `element-stop-button-dark` | element | advisory | 98.75% | 22.16% | 31×31 · 31×31 |

## Differences to expect

- GTK uses a toolbar inside its main window for actions in the macOS menu bar.
  The window chrome, typography, icons, and native button colors therefore
  contribute differences across the board and both conversation screens.
  The fixture tasks are created during each run, so their date labels can
  change when the captures are taken on different days, and so can the
  Scheduled Tasks popover's next-run times.
- GTK Settings presents General and System Prompts within the main window.
  macOS presents the same controls in a separate tabbed Settings window.
  The Plugin Catalog is likewise a window of its own on macOS and a page of
  the main window on GTK, so its fixture is an element crop.
- The folder chooser and theme menu use native presentation on each platform.
  The chooser can follow the desktop appearance and show different filesystem
  paths even when the initial folder points to the same fixture.
- Popover placement and shadow rendering use the platform windowing system.
  The repository popover shows the same pending repository and resolved branches.
  A GTK menu, popover or tooltip crop includes GTK's shadow margin around its
  surface; the macOS crop is the menu's or help tag's own frame.
