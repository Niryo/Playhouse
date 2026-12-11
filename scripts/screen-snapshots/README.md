# Whole-screen pixel comparisons

Run the focused GTK capture case and compare it with the checked-in Tart references in Docker:

```sh
scripts/test-linux-core.sh --screens /tmp/playhouse-screen-comparison
```

Open `comparison/report.html` inside the output directory. Each fixture also has
a `side-by-side.png` with macOS on the left and Linux on the right. The runner
selects only the capture case in `fixtures.json`. CI does not run these comparisons.

The case uses the same committed repository fixture and board data on both
platforms. It captures a 1680 × 900 app window in dark and light appearance.
The Settings window and folder chooser on macOS, and their GTK counterparts,
are shown in front of the app window. See the fixture manifest for the
platform differences considered when reviewing each pair. Missing captures,
blank GTK captures, and mismatched dimensions fail even in advisory mode.

Refresh the references from a successful focused run in Tart:

```sh
PLAYHOUSE_UI_SCREEN_WIDTH=1920 PLAYHOUSE_UI_SCREEN_HEIGHT=1200 \
  scripts/test-ui-tart.sh --case test_whole_screen_appearance
python3 scripts/screen-snapshots/screens.py export \
  /path/to/Playhouse-UI-batch-01.xcresult scripts/screen-snapshots/macos
```

The exporter requires Pillow. It normalizes a 2× Tart capture to one pixel
per layout point and rejects other sizes. Review the pairs before committing
updated reference PNGs.

## Differences to expect

- GTK uses a toolbar inside its main window for actions in the macOS menu bar.
  The window chrome, typography, icons, and native button colors therefore
  contribute differences across the board and both conversation screens.
  The fixture tasks are created during each run, so their date labels can
  change when the captures are taken on different days.
- GTK Settings presents General and System Prompts within the main window.
  macOS presents the same controls in a separate tabbed Settings window.
- The folder chooser and theme menu use native presentation on each platform.
  The chooser can follow the desktop appearance and show different filesystem
  paths even when the initial folder points to the same fixture.
- Popover placement and shadow rendering use the platform windowing system.
  The repository popover shows the same pending repository and resolved branches.
