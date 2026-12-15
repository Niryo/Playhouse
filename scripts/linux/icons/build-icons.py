#!/usr/bin/env python3
"""Builds the GTK app's icon set (Playhouse/Resources/LinuxIcons) from openly licensed icon sets.

Each PHIcon's SF Symbol gets one symbolic SVG, drawn from the layers `icons.json` names (Lucide,
Tabler or Phosphor glyphs, or hand-made shapes) and fitted to the symbol's measured frame, ink box
and regular stroke weight in `sf-metrics.json` (made on macOS by measure-sf-symbols.swift). The
SVG's width and height are the SF Symbol's frame at 100 pt, so the app sizes it the way SwiftUI
sizes the symbol. Runs in the Linux dev image (build.sh), which renders with GTK's own SVG
renderer (GtkSvg) to measure each glyph; see Playhouse/Resources/LinuxIcons/README.md.

usage: build-icons.py <icons.json> <sf-metrics.json> <sources-dir> <output-dir> [--review <review-dir>]

--review also draws each glyph at twice its 100-point frame, for comparing with the SF Symbol.
"""
import json
import math
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

import gi

gi.require_version("Gtk", "4.0")
gi.require_version("Gsk", "4.0")
gi.require_version("Gdk", "4.0")
gi.require_version("Graphene", "1.0")
from gi.repository import Gdk, GLib, Graphene, Gsk, Gtk  # noqa: E402
from PIL import Image  # noqa: E402

SVG_NS = "http://www.w3.org/2000/svg"
SHAPES = {"path", "rect", "circle", "ellipse", "line", "polyline", "polygon"}
# SF Symbols' regular stroke at 100 pt, measured from `circle`'s ring.
STROKE = 8.25
CLASSES = {
    "stroke": "foreground-stroke transparent-fill",
    "fill": "foreground-fill",
    "both": "foreground-stroke foreground-fill",
}
# GtkSvg's symbolic foreground, with black for other renderers. GTK 4.22 also colors a shape from
# its classes alone, but GTK 4.24 only does that with GTK_SVG_TRADITIONAL_SYMBOLIC (which ignores
# stroke-width), and fills a shape with no paint in black.
FOREGROUND = "url(#gpa:foreground) rgb(0,0,0)"
PAINTS = {
    "stroke": {"fill": "none", "stroke": FOREGROUND},
    "fill": {"fill": FOREGROUND},
    "both": {"fill": FOREGROUND, "stroke": FOREGROUND},
}
SOURCES = {
    # directory under the sources root, default mode, design grid size
    "lucide": ("lucide/icons", "stroke", 24),
    "tabler": ("tabler/icons/outline", "stroke", 24),
    "tabler-filled": ("tabler/icons/filled", "fill", 24),
    "phosphor-fill": ("phosphor/assets/fill", "fill", 256),
}

ET.register_namespace("", SVG_NS)


def local(tag):
    return tag.rsplit("}", 1)[-1]


def shapes(element):
    """The drawable shapes of a source SVG, without styling, as SVG text."""
    out = []
    for child in element:
        name = local(child.tag)
        if name == "g":
            out.extend(shapes(child))
            continue
        if name not in SHAPES:
            continue
        if name == "path" and child.get("d", "").replace(" ", "") in ("M0 0h24v24H0z", "M00h24v24H0z"):
            continue  # Tabler's invisible bounding box
        attributes = {k: v for k, v in child.attrib.items()
                      if local(k) not in ("class", "stroke", "fill", "stroke-width", "style")}
        out.append((name, attributes))
    return out


def layer_shapes(layer, sources):
    if "svg" in layer:
        root = ET.fromstring(f'<svg xmlns="{SVG_NS}">{layer["svg"]}</svg>')
        return shapes(root), layer.get("mode", "stroke"), 1.0
    kind, name = layer["src"].split("/", 1)
    directory, mode, grid = SOURCES[kind]
    root = ET.parse(sources / directory / f"{name}.svg").getroot()
    return shapes(root), layer.get("mode", mode), 24 / grid


def transform_scale(transform):
    if not transform:
        return 1.0
    match = re.search(r"scale\(([-\d.]+)", transform)
    if match:
        return abs(float(match.group(1)))
    match = re.search(r"matrix\(([-\d.]+)\s+([-\d.]+)", transform)
    if match:
        return math.hypot(float(match.group(1)), float(match.group(2)))
    return 1.0


def body(spec, sources, stroke):
    """The glyph's layers in its 24-unit design grid, with `stroke` the stroke width in grid units."""
    groups = []
    for layer in spec["layers"]:
        items, mode, grid_scale = layer_shapes(layer, sources)
        transform = layer.get("transform", "")
        scale = transform_scale(transform) * grid_scale
        if grid_scale != 1:
            transform = f"{transform} scale({grid_scale:g})".strip()
        elements = []
        for name, attributes in items:
            attributes = dict(attributes)
            attributes["class"] = CLASSES[mode]
            attributes.update(PAINTS[mode])
            # GtkSvg doesn't inherit stroke styling from a group or the root, so each shape carries it.
            if mode != "fill":
                attributes.setdefault("stroke-width", f"{stroke / scale:.4g}")
                attributes.setdefault("stroke-linecap", "round")
                attributes.setdefault("stroke-linejoin", "round")
            text = " ".join(f'{k}="{v}"' for k, v in attributes.items())
            elements.append(f"<{name} {text}/>")
        attrs = f' transform="{transform}"' if transform else ""
        groups.append(f'<g{attrs}>{"".join(elements)}</g>' if attrs else "".join(elements))
    return "".join(groups)


def document(content, width, height, view_box, note=""):
    comment = f"<!-- {note} -->" if note else ""
    return f'<svg xmlns="{SVG_NS}" width="{width:g}" height="{height:g}" viewBox="{view_box}">{comment}{content}</svg>'



class Renderer:
    def __init__(self):
        Gtk.init()
        self.renderer = Gsk.CairoRenderer.new()
        self.renderer.realize_for_display(Gdk.Display.get_default())

    def render(self, svg_text, width, height, path):
        svg = Gtk.Svg.new_from_bytes(GLib.Bytes.new(svg_text.encode()))
        snapshot = Gtk.Snapshot()
        rect = Graphene.Rect().init(0, 0, width, height)
        snapshot.append_color(Gdk.RGBA(red=1, green=1, blue=1, alpha=1), rect)
        black = Gdk.RGBA(red=0, green=0, blue=0, alpha=1)
        svg.snapshot_symbolic(snapshot, width, height, [black, black, black, black])
        self.renderer.render_texture(snapshot.to_node(), rect).save_to_png(str(path))
        return Image.open(path).convert("L")

    def close(self):
        self.renderer.unrealize()


def ink_box(image, threshold=128):
    mask = image.point(lambda v: 255 if v < threshold else 0)
    return mask.getbbox()


def build(name, spec, metrics, sources, renderer, scratch):
    sf = metrics[name]
    width, height = sf["width"], sf["height"]
    x0, y0, x1, y1 = sf["ink"]
    # Measure the glyph's skeleton with hairline strokes, 20 pixels per grid unit.
    hairline = 0.1
    probe = renderer.render(document(body(spec, sources, hairline), 480, 480, "0 0 24 24"),
                            480, 480, scratch / "probe.png")
    box = ink_box(probe, 200)
    if box is None:
        raise SystemExit(f"{name}: the glyph draws nothing")
    gx0, gy0, gx1, gy1 = (v / 20 for v in box)
    stroked = any(layer.get("mode", "fill" if layer.get("src", "").split("/")[0] in ("tabler-filled", "phosphor-fill") else "stroke") != "fill"
                  for layer in spec["layers"])
    stroke = spec.get("stroke", STROKE)
    inset = stroke / 2 if stroked else 0
    target_w, target_h = (x1 - x0) - 2 * inset, (y1 - y0) - 2 * inset
    if stroked:
        gx0, gy0, gx1, gy1 = gx0 + hairline / 2, gy0 + hairline / 2, gx1 - hairline / 2, gy1 - hairline / 2
    glyph_w, glyph_h = max(gx1 - gx0, 1e-3), max(gy1 - gy0, 1e-3)
    fit = spec.get("fit", "mean")
    kx, ky = target_w / glyph_w, target_h / glyph_h
    if glyph_w < 1:
        fit = "height"
    if glyph_h < 1:
        fit = "width"
    k = {"width": kx, "height": ky, "min": min(kx, ky)}.get(fit, math.sqrt(kx * ky))
    ox = (x0 + x1) / 2 - k * (gx0 + gx1) / 2
    oy = (y0 + y1) / 2 - k * (gy0 + gy1) / 2
    view_box = f"{-ox / k:.4f} {-oy / k:.4f} {width / k:.4f} {height / k:.4f}"
    origins = sorted({layer["src"] if "src" in layer else "hand-made" for layer in spec["layers"]})
    return document(body(spec, sources, stroke / k), width, height, view_box, "From " + ", ".join(origins))


def main():
    arguments = sys.argv[1:]
    review = None
    if "--review" in arguments:
        index = arguments.index("--review")
        review = Path(arguments[index + 1])
        review.mkdir(parents=True, exist_ok=True)
        del arguments[index:index + 2]
    icons_path, metrics_path, sources, output = arguments
    icons = json.loads(Path(icons_path).read_text())
    metrics = json.loads(Path(metrics_path).read_text())
    missing = sorted(set(metrics) - set(icons))
    if missing:
        raise SystemExit("icons.json has no glyph for: " + ", ".join(missing))
    output = Path(output)
    output.mkdir(parents=True, exist_ok=True)
    scratch = Path("/tmp/playhouse-icon-build")
    scratch.mkdir(exist_ok=True)
    for stale in output.glob("*.svg"):
        if stale.stem not in icons:
            stale.unlink()
    renderer = Renderer()
    for name in sorted(icons):
        if name not in metrics:
            raise SystemExit(f"{name} is not a PHIcon symbol")
        svg = build(name, icons[name], metrics, Path(sources), renderer, scratch)
        (output / f"{name}.svg").write_text(svg + "\n")
        if review:
            sf = metrics[name]
            renderer.render(svg, round(sf["width"] * 2), round(sf["height"] * 2), review / f"{name}.png")
    renderer.close()


if __name__ == "__main__":
    main()
