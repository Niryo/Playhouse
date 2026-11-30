# Atom snapshot comparison

Use matching PNG filenames in the Mac reference and Linux capture directories. The filename is the fixture ID followed by `.png`. Include the atom, state, theme, and scale in each ID. Keep the capture canvas, scale, and background fixed across both platforms.

In the macOS test VM, render the reference images with the production atom registry and Plugin Catalog pages:

```sh
swift run --package-path Playhouse playhouse-atom-snapshots \
  scripts/atom-snapshots/catalog-fixtures.json \
  Playhouse/Resources/PluginRuntime /tmp/playhouse-mac-atom-references
```

Both capture tools use the production atom registry. An optional `nodeIDs` list selects Catalog elements by test ID in the order they should appear. Set `hosted: true` for a macOS control that needs an AppKit window to render. The macOS tool captures that window's content at the fixture's theme and scale.

Run the comparator with Pillow installed. The Linux port Docker image includes Pillow and runs the calibration tests as part of `scripts/test-linux-core.sh`.

Capture the same specimens in the Linux Docker session:

```sh
scripts/test-linux-core.sh --atoms /tmp/playhouse-atom-comparison
```

Both isolated Divider lines require exact matches. Stack, Spacer, and Button specimens have measured limits in the manifest. Other specimens report their differences for review, including GTK switch geometry, native font rendering, and the fallback for the hammer icon.

```sh
python3 scripts/atom-snapshots/compare.py \
  --manifest fixtures.json --reference mac --candidate linux --output results
```

The manifest holds a `fixtures` array. Each record has an `id`, a `comparison` mode, and `platforms`. Use `["macos", "linux"]` for fixtures the Docker runner captures and compares. A Mac-only preview uses `["macos"]`, advisory mode, and a `linuxExclusion` reason. The runner discovers every Linux fixture from the manifest.

- `exact` fails for any changed pixel.
- `tolerance` requires a `reason`, a `maxChannelDelta` from 0 to 254, and a `maxChangedFraction` from 0 up to 1. The comparison counts pixels exceeding the per-channel limit and fails when their fraction exceeds the budget.
- `advisory` requires a `reason` and publishes any pixel differences for review.

Missing PNGs and unequal dimensions fail in all modes. The output includes the two captures normalized to sRGB, a heatmap for each pair of the same size, and a machine-readable `results.json`.
