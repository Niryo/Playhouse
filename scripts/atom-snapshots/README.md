# Atom snapshot comparison

Use matching PNG filenames in the Mac reference and Linux capture directories. The filename is the fixture ID followed by `.png`. Include the atom, state, theme, and scale in each ID. Keep the capture canvas, scale, and background fixed across both platforms.

Render the macOS references in the shared Tart VM, never on the host. The runner copies the checkout into the VM, runs `playhouse-atom-snapshots` there with the production atom registry and Plugin Catalog pages, in UTC and `en_US` like the Docker image, and replaces the PNGs and `environment.json` in `scripts/atom-snapshots/macos`:

```sh
scripts/test-ui-tart.sh --atom-references
```

It waits for the same `.e2e.lock` and VM lock as the UI tests. Commit the updated references with the fixture change that needs them.

Every atom in the registry has fixtures, at least one light and one dark, and `test_compare.py` fails when an atom has none or a fixture has no committed reference. Each fixture renders its atom's Plugin Catalog page. Make the canvas tall enough for all of its content: SwiftUI shortens text that has a `lineLimit` to fit a canvas that is too short, which no catalog page does. An optional `nodeIDs` list selects Catalog elements by test ID in the order they should appear. An optional `events` list (`{"testID", "event", "value"?}`) sends events to Catalog elements before the capture, for a state the page reaches only through interaction, such as an open `Page` or a collapsed `Disclosure`. Set `offsetShadows: true` (with `hosted`) for atoms whose shadow has a vertical offset: drawn into a bitmap, AppKit would cast it upward, while the app's window casts it downward. Set `hosted: true` for a macOS control that needs an AppKit window to render. The macOS tool captures that window's content at the fixture's theme and scale, drawn as the active app's key window so controls show the look people see (an accent prominent button, on switch and chosen segment) rather than an inactive window's gray. A fixture with an accent fill or stroke needs `hosted: true` too: SwiftUI's windowless renderer draws the accent a lighter blue than `controlAccentColor`, which the app's windows use. Set `scaledArtwork: true` (with `hosted`) for a control AppKit draws from bitmap artwork, as a progress indicator: the VM's display has one pixel per point, so without it a 2x fixture shows the 1x artwork enlarged. A progress indicator is stopped before the capture: it rests on the first of its 24 frames, so the Spinner references never depend on when they were taken. `electron/src/renderer/atoms/spinnerFrames.ts` draws the same frames, and Electron's capture disables animations, which leaves the first frame. A presented `Modal` or `Popover` opens its own window, so their fixtures capture only the presenters.

Run the comparator with Pillow installed. The Linux port Docker image includes Pillow and runs the calibration tests as part of `scripts/test-linux-core.sh`.

Capture the same specimens in the Linux Docker session:

```sh
scripts/test-linux-core.sh --atoms /tmp/playhouse-atom-comparison
```

Both isolated Divider lines require exact matches. The remaining Stack, Spacer, and Divider fixtures have measured limits, as do the Text, Markdown, Icon, Image, Label, Button, Toggle, PillPicker, Segmented, TextField, Menu, Editor, and DatePicker fixtures. The input fixtures capture the controls without GTK's automatic window-opening edit focus. Advisory fixtures report differences for review.

```sh
python3 scripts/atom-snapshots/compare.py \
  --manifest fixtures.json --reference mac --candidate linux --output results
```

The manifest holds a `fixtures` array. Each record has an `id`, a `comparison` mode, and `platforms`. Use `["macos", "linux"]` for fixtures the Docker runner captures and compares. A Mac-only preview uses `["macos"]`, advisory mode, and a `linuxExclusion` reason. The runner discovers every Linux fixture from the manifest.

- `exact` fails for any changed pixel.
- `tolerance` requires a `reason`, a `maxChannelDelta` from 0 to 254, and a `maxChangedFraction` from 0 up to 1. The comparison counts pixels exceeding the per-channel limit and fails when their fraction exceeds the budget.
- `advisory` requires a `reason` and publishes any pixel differences for review.

Set `requiresForeground: true` for a sparse fixture on a solid canvas when a blank capture could fall within its pixel budget. A capture must then have a channel range greater than the comparison delta.

New fixtures start in `advisory` mode with a reason, so CI stays green while their differences are measured; tighten each to `exact` or a measured `tolerance` once its atom matches.

Missing PNGs and unequal dimensions fail in all modes, and a fixture the Linux tool fails to capture has no PNG. The output includes the two captures normalized to sRGB, a heatmap for each pair of the same size, a machine-readable `results.json`, and `report.md` and `report.html`, which list every fixture sorted by its share of changed pixels (fixtures that could not be measured first) with its mode, status and reason. The HTML report shows each reference, capture and heatmap side by side. CI uploads the whole directory as the `playhouse-linux-atoms` artifact and adds `report.md` to the job summary.
