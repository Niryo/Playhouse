# Linux icons

The glyphs the GTK app draws for every `PHIcon` (`PHBundledIcons` in
`Playhouse/UI/Linux/GTKBundledIcons.swift`), one `<SF Symbol name>.svg` each, so icons
look like macOS's SF Symbols on every desktop and icon theme. Apple's license doesn't
allow shipping SF Symbols on Linux, so each glyph is drawn from an openly licensed set
whose silhouette matches the symbol, or by hand where none does.
`scripts/linux/stage-desktop-assets.sh` stages them as `Assets/Icons` beside the
executables, the `.deb` included.

Each SVG is symbolic: its shapes carry GTK's `foreground-stroke`, `foreground-fill` and
`transparent-fill` classes and paint only in GtkSvg's symbolic foreground
(`url(#gpa:foreground) rgb(0,0,0)`, black in other renderers), so GTK's SVG renderer
(`GtkSvg`) draws them in the widget's color and thickens their strokes with the icon's
weight. GTK 4.22 colors a shape from its classes alone, but GTK 4.24 does that only in its
traditional symbolic mode (which ignores `stroke-width`) and otherwise fills a shape with no
paint in black, so the paint is spelled out; GTK 4.22 draws both forms the same. Its `width`
and `height` are the SF Symbol's SwiftUI frame at 100 points, regular weight, and its
`viewBox` places the drawing on the symbol's measured ink box with SF's regular stroke
(8.25 points at 100 points), so an icon takes the symbol's frame, optical size and baseline
at any point size. The GTK weights that give SF Symbols' heavier strokes are in
`PHBundledIcons.gtkWeight`.

A plugin names its icons as SF Symbols. A name with a `PHIcon` case draws that case's glyph;
any other (macOS draws every SF Symbol, and Apple's glyphs can't be bundled) draws the
`puzzlepiece.extension` glyph in its place (`PHBundledIcons.substitute`), recorded once per
name as `icons.bundled.substituted` in the diagnostics, so a plugin's icon-only button stays
visible. The built-in plugins' icons are cases, so they draw their own glyphs.

`scripts/check-icon-glyphs.py` fails the build (the app's first build phase, the Linux
asset staging, `scripts/test-e2e.sh` and CI) when a `PHIcon` case has no glyph, a glyph has
no frame or paints a shape in anything but the symbolic foreground its classes name, or the Icon catalog page's gallery doesn't list every icon. The
gallery's atom snapshots (`icon-gallery.*` in `scripts/atom-snapshots/catalog-fixtures.json`)
show every icon on macOS beside Linux.

## Adding or changing a glyph

1. Add the case to `PHIcon` (its `sfSymbolName` and `PHIcon(named:)` entry) and its name to
   the `ICONS` list in `Playhouse/Resources/PluginRuntime/catalog/Icon.js`.
2. On a Mac, measure the symbols' frames and ink boxes into `scripts/linux/icons/sf-metrics.json`
   (numbers only; no glyph data leaves the Mac):

   ```sh
   swiftc -O scripts/linux/icons/measure-sf-symbols.swift -o /tmp/measure-sf
   /tmp/measure-sf Playhouse/UI/Neutral/PHIcon.swift scripts/linux/icons/sf-metrics.json /tmp/sf-renders
   ```

3. Name the glyph's layers in `scripts/linux/icons/icons.json`: a source icon
   (`lucide/<name>`, `tabler/<name>`, `tabler-filled/<name>` or `phosphor-fill/<name>`) or
   hand-made shapes (`svg`) in a 24-unit grid, each with an optional `transform` and a `mode`
   (`stroke`, `fill` or `both`; source sets default to their own). `fit` (`width`, `height`,
   `min`) and `stroke` override the fitting.
4. Regenerate the set with `scripts/linux/icons/build.sh [review-directory]`, which downloads
   the pinned icon sets, fits each glyph to its symbol in the Linux dev image and runs the
   check. With a review directory it also draws each glyph at twice its 100-point frame,
   to lay beside `/tmp/sf-renders`.
5. Refresh the gallery's macOS references (`scripts/test-ui-tart.sh --atom-references`)
   and compare them with `scripts/test-linux-core.sh --atoms <directory>`.

## Sources

| Set | Version | Used for | License |
| --- | --- | --- | --- |
| [Lucide](https://lucide.dev) | `lucide-static` 1.84.0 | outlined glyphs | ISC, parts MIT from Feather (`Lucide-LICENSE.txt`) |
| [Tabler Icons](https://tabler.io/icons) | `@tabler/icons` 3.54.0 | filled glyphs (`.fill` symbols), `lightbulb.max`, `questionmark` | MIT (`Tabler-LICENSE.txt`) |
| [Phosphor](https://phosphoricons.com) | `@phosphor-icons/core` 2.1.1 | `hand.raised.fill` | MIT (`Phosphor-LICENSE.txt`) |

Each SVG names its sources in a comment; `hand-made` marks shapes drawn for Playhouse.
