#!/usr/bin/env python3
"""Compare Linux atom captures with reviewed macOS PNGs."""

import argparse
import html
import io
import json
import math
from pathlib import Path
import re

from PIL import Image, ImageChops, ImageCms


# A channel delta above this is a visible difference rather than rasterization noise.
VISIBLE_DELTA = 16


def parse_fixtures(manifest):
    fixtures = json.loads(manifest.read_text(encoding="utf-8"))["fixtures"]
    if not isinstance(fixtures, list) or not fixtures:
        raise ValueError("The atom manifest must contain at least one fixture.")
    names = set()
    for fixture in fixtures:
        name = fixture["id"]
        if not re.fullmatch(r"[a-z0-9]+(?:[._-][a-z0-9]+)*", name) or name in names:
            raise ValueError(f"Invalid or duplicate atom fixture ID: {name}")
        names.add(name)
        mode = fixture["comparison"]
        if mode not in ("exact", "tolerance", "advisory"):
            raise ValueError(f"{name}: unknown comparison mode {mode}")
        platforms = fixture["platforms"]
        if platforms not in (["macos"], ["macos", "linux"]):
            raise ValueError(f"{name}: platforms must declare the Mac reference and whether Linux captures it")
        if "linux" not in platforms and (mode != "advisory" or not fixture.get("linuxExclusion", "").strip()):
            raise ValueError(f"{name}: a Mac-only preview needs advisory mode and a linuxExclusion reason")
        if mode != "exact" and not fixture.get("reason", "").strip():
            raise ValueError(f"{name}: {mode} comparison needs a reason")
        if "screen" in fixture and not (isinstance(fixture["screen"], str) and fixture["screen"].strip()):
            raise ValueError(f"{name}: screen must name the group the fixture is reported under")
        crop = fixture.get("crop", "window")
        if crop not in ("window", "element"):
            raise ValueError(f"{name}: crop must be window or element")
        if crop == "element" and not (isinstance(fixture.get("element"), str) and fixture["element"].strip()):
            raise ValueError(f"{name}: an element crop needs the element's accessibility identifier")
        if type(fixture.get("requiresForeground", False)) is not bool:
            raise ValueError(f"{name}: requiresForeground must be a boolean")
        if mode == "tolerance":
            delta = fixture["maxChannelDelta"]
            fraction = fixture["maxChangedFraction"]
            if type(delta) is not int or not 0 <= delta < 255:
                raise ValueError(f"{name}: maxChannelDelta must be an integer from 0 to 254")
            if type(fraction) not in (int, float) or not math.isfinite(fraction) or not 0 <= fraction < 1:
                raise ValueError(f"{name}: maxChangedFraction must be from 0 up to 1")
        if "maxSizeDelta" in fixture:
            size_delta = fixture["maxSizeDelta"]
            if crop != "element" or mode != "tolerance":
                raise ValueError(f"{name}: maxSizeDelta applies only to an element crop in tolerance mode")
            if type(size_delta) is not int or not 0 <= size_delta <= 64:
                raise ValueError(f"{name}: maxSizeDelta must be an integer from 0 to 64")
    return fixtures


def read_capture(directory, fixture):
    with Image.open(directory / f"{fixture}.png") as capture:
        if capture.format != "PNG":
            raise ValueError(f"{fixture}: expected a PNG capture")
        pixels = capture.convert("RGBA")
        profile = capture.info.get("icc_profile")
        if profile:
            source_space = ImageCms.ImageCmsProfile(io.BytesIO(profile))
            pixels = ImageCms.profileToProfile(pixels, source_space, ImageCms.createProfile("sRGB"))
        pixels.info.clear()
        return pixels


def pad(image, size):
    canvas = Image.new("RGBA", size, (0, 0, 0, 0))
    canvas.paste(image, (0, 0))
    return canvas


def compare(fixture, reference_dir, candidate_dir, output_dir):
    name = fixture["id"]
    mode = fixture["comparison"]
    reference = read_capture(reference_dir, name)
    candidate = read_capture(candidate_dir, name)
    output = output_dir / name
    output.mkdir(parents=True, exist_ok=True)
    reference.save(output / "macos.png")
    candidate.save(output / "linux.png")
    result = {"id": name, "comparison": mode, "referenceSize": reference.size, "candidateSize": candidate.size}
    if "screen" in fixture:
        result["screen"] = fixture["screen"]
    if reference.size != candidate.size:
        # A gated element crop may differ in size by up to its maxSizeDelta in each dimension
        # (each platform's font sets a menu's or tooltip's size); the area only one covers still
        # counts against its tolerance.
        size_delta = fixture.get("maxSizeDelta", 0) if mode == "tolerance" else None
        within = size_delta is not None and all(abs(a - b) <= size_delta for a, b in zip(reference.size, candidate.size))
        if fixture.get("crop") != "element" or (mode != "advisory" and not within):
            return {**result, "status": "failed", "reason": "Capture dimensions differ."}
        # An element is as large as each platform lays it out, so its size is part of what an
        # element crop measures: both sit at the top left of one canvas, and the area only one
        # of them covers counts as changed.
        canvas = (max(reference.width, candidate.width), max(reference.height, candidate.height))
        reference, candidate = (pad(image, canvas) for image in (reference, candidate))

    difference = ImageChops.difference(reference, candidate)
    red, green, blue, alpha = difference.split()
    strongest_delta = ImageChops.lighter(ImageChops.lighter(red, green), ImageChops.lighter(blue, alpha))
    counts = strongest_delta.histogram()
    changed_pixels = sum(counts[1:])
    delta = fixture["maxChannelDelta"] if mode == "tolerance" else 0
    limit = fixture["maxChangedFraction"] if mode == "tolerance" else 0
    changed_fraction = sum(counts[delta + 1:]) / sum(counts)
    total_pixels = sum(counts)
    heatmap = strongest_delta.point([0] + [max(96, value) for value in range(1, 256)])
    Image.merge("RGB", (heatmap, Image.new("L", reference.size), Image.new("L", reference.size))).save(output / "diff.png")
    status = "passed" if changed_fraction <= limit else "failed"
    if mode == "advisory" and changed_pixels:
        status = "advisory"
    reason = fixture.get("reason")
    if fixture.get("requiresForeground") and max(high - low for low, high in candidate.getextrema()) <= delta:
        status = "failed"
        reason = "The capture has no visible foreground."
    return {
        **result,
        "status": status,
        "changedPixels": changed_pixels,
        "changedFraction": changed_pixels / total_pixels,
        "changedFractionAboveTolerance": changed_fraction,
        # Pixels that differ visibly, past anti-aliasing and near-equal colors, for advisory review.
        "visiblyChangedFraction": sum(counts[VISIBLE_DELTA + 1:]) / total_pixels,
        "maxChannelDelta": strongest_delta.getextrema()[1],
        "reason": reason,
    }


def difference(result):
    """Sort key: captures that could not be measured first, then the largest share of changed pixels."""
    return ("changedFraction" in result, -result.get("changedFraction", 0), result["id"])


def percent(value):
    return "" if value is None else f"{value * 100:.2f}%"


def write_reports(results, output):
    """Write report.md and report.html, every fixture sorted by how much it differs.

    Fixtures that name a `screen` are grouped by it: a summary lists each screen's
    fixtures and changed pixels, and each screen's fixtures follow in their own table.
    """
    rows = sorted(results, key=difference)
    counts = {status: sum(result["status"] == status for result in rows) for status in ("failed", "advisory", "passed")}
    summary = f"{len(rows)} fixtures: {counts['failed']} failed, {counts['advisory']} advisory, {counts['passed']} passed."
    groups = {}
    for result in rows:
        groups.setdefault(result.get("screen"), []).append(result)
    grouped = any(screen is not None for screen in groups)
    # Screens in the order of their most-changed fixture, so the worst screen comes first.
    screens = sorted(groups, key=lambda screen: difference(groups[screen][0]))
    title = "Screen pixel parity" if grouped else "Atom pixel parity"
    header = ("| # | Fixture | Mode | Status | Changed | Visibly changed | Above tolerance | Max delta "
              "| Size (macOS · Linux) | Reason |")
    lines = [f"# {title}", "", summary, ""]
    if grouped:
        lines += ["| Screen | Fixtures | Mean changed | Most changed | Mean visibly changed |", "| --- | --: | --: | --: | --: |"]
        for screen in screens:
            lines.append(f"| {screen or 'Other'} | {len(groups[screen])} | {percent(mean_changed(groups[screen]))} "
                         f"| {percent(max_changed(groups[screen]))} | {percent(mean_changed(groups[screen], 'visiblyChangedFraction'))} |")
        lines.append("")
    sections = []
    for screen in screens:
        if grouped:
            lines += [f"## {screen or 'Other'}", ""]
        lines += [header, "| --: | --- | --- | --- | --: | --: | --: | --: | --- | --- |"]
        cells = []
        for rank, result in enumerate(groups[screen], 1):
            reason = (result.get("reason") or "").replace("|", "\\|").replace("\n", " ")
            sizes = size_text(result)
            lines.append(f"| {rank} | `{result['id']}` | {result.get('comparison', '')} | {result['status']} "
                         f"| {percent(result.get('changedFraction'))} | {percent(result.get('visiblyChangedFraction'))} "
                         f"| {percent(result.get('changedFractionAboveTolerance'))} "
                         f"| {result.get('maxChannelDelta', '')} | {sizes} | {reason} |")
            name = html.escape(result["id"])
            images = "".join(
                f'<a href="{name}/{image}.png"><img src="{name}/{image}.png" alt="{name} {image}"></a>'
                for image in ("macos", "linux", "diff") if (output / result["id"] / f"{image}.png").is_file())
            cells.append(
                f'<tr class="{html.escape(result["status"])}"><td>{rank}</td><td><code>{name}</code></td>'
                f'<td>{html.escape(result.get("comparison", ""))}</td><td>{html.escape(result["status"])}</td>'
                f'<td>{percent(result.get("changedFraction"))}</td><td>{percent(result.get("visiblyChangedFraction"))}</td>'
                f'<td>{percent(result.get("changedFractionAboveTolerance"))}</td>'
                f'<td>{result.get("maxChannelDelta", "")}</td><td>{html.escape(sizes)}</td>'
                f'<td>{html.escape(result.get("reason") or "")}</td><td class="images">{images}</td></tr>')
        lines.append("")
        heading = f'<h2 id="{slug(screen)}">{html.escape(screen or "Other")}</h2>' if grouped else ""
        sections.append(f"""{heading}
<table><tr><th>#</th><th>Fixture</th><th>Mode</th><th>Status</th><th>Changed</th><th>Visibly changed</th><th>Above tolerance</th><th>Max delta</th><th>Size (macOS · Linux)</th><th>Reason</th><th>macOS · Linux · diff</th></tr>
{chr(10).join(cells)}
</table>""")
    (output / "report.md").write_text("\n".join(lines), encoding="utf-8")
    overview = ""
    if grouped:
        overview = ("<table><tr><th>Screen</th><th>Fixtures</th><th>Mean changed</th><th>Most changed</th>"
                    "<th>Mean visibly changed</th></tr>") + "".join(
            f"<tr><td><a href=\"#{slug(screen)}\">{html.escape(screen or 'Other')}</a></td>"
            f"<td>{len(groups[screen])}</td><td>{percent(mean_changed(groups[screen]))}</td>"
            f"<td>{percent(max_changed(groups[screen]))}</td>"
            f"<td>{percent(mean_changed(groups[screen], 'visiblyChangedFraction'))}</td></tr>" for screen in screens) + "</table>"
    (output / "report.html").write_text(f"""<!doctype html>
<html><head><meta charset="utf-8"><title>{title}</title><style>
body {{ font: 13px -apple-system, system-ui, sans-serif; margin: 24px; }}
table {{ border-collapse: collapse; margin-bottom: 18px; }} td, th {{ border-bottom: 1px solid #ddd; padding: 6px; text-align: left; vertical-align: top; }}
tr.failed td:nth-child(4) {{ color: #c00; font-weight: 600; }} tr.advisory td:nth-child(4) {{ color: #b60; }}
.images img {{ max-width: 220px; max-height: 160px; margin-right: 6px; border: 1px solid #ccc; image-rendering: pixelated; }}
</style></head><body><h1>{title}</h1><p>{html.escape(summary)} Sorted by the share of changed pixels;
each row shows the macOS reference, the Linux capture and their difference.</p>
{overview}
{chr(10).join(sections)}
</body></html>
""", encoding="utf-8")


def slug(screen):
    """An HTML id for a screen's section: its name in lowercase, words joined by hyphens."""
    return re.sub(r"[^a-z0-9]+", "-", (screen or "Other").lower()).strip("-")


def measured(results, key="changedFraction"):
    return [result[key] for result in results if key in result]


def mean_changed(results, key="changedFraction"):
    values = measured(results, key)
    return sum(values) / len(values) if values else None


def max_changed(results):
    values = measured(results)
    return max(values) if values else None


def size_text(result):
    sizes = [result.get(key) for key in ("referenceSize", "candidateSize")]
    if not all(sizes):
        return ""
    return " · ".join(f"{width}×{height}" for width, height in sizes)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--reference", type=Path)
    parser.add_argument("--candidate", type=Path)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--list-linux", action="store_true", help="Print the fixture IDs the GTK runner must capture.")
    parser.add_argument("--fixture", action="append", default=[], help="Compare only this fixture ID. Repeat to select several.")
    args = parser.parse_args()
    try:
        fixtures = parse_fixtures(args.manifest)
    except (KeyError, OSError, TypeError, ValueError) as error:
        parser.error(f"Invalid fixture manifest: {error}")
    linux = [fixture for fixture in fixtures if "linux" in fixture["platforms"]]
    if args.list_linux:
        if not linux:
            parser.error("The atom manifest has no Linux fixtures.")
        for fixture in linux:
            print(fixture["id"])
        return 0
    if args.reference is None or args.candidate is None or args.output is None:
        parser.error("Comparing fixtures requires --reference, --candidate, and --output.")
    if args.fixture:
        selected = set(args.fixture)
        if len(selected) != len(args.fixture) or selected - {fixture["id"] for fixture in fixtures}:
            parser.error("Selected fixture IDs must be unique and declared in the manifest.")
        fixtures = [fixture for fixture in fixtures if fixture["id"] in selected]
    else:
        if not linux:
            parser.error("The atom manifest has no Linux fixtures.")
        fixtures = linux
    args.output.mkdir(parents=True, exist_ok=True)
    results = []
    for fixture in fixtures:
        try:
            result = compare(fixture, args.reference, args.candidate, args.output)
        except (OSError, ValueError, ImageCms.PyCMSError) as error:
            result = {"id": fixture["id"], "status": "failed", "reason": str(error)}
            if "screen" in fixture:
                result["screen"] = fixture["screen"]
        results.append(result)
        print(f"{result['id']}: {result['status']}")
    (args.output / "results.json").write_text(json.dumps(results, indent=2) + "\n", encoding="utf-8")
    write_reports(results, args.output)
    return int(any(result["status"] == "failed" for result in results))


if __name__ == "__main__":
    raise SystemExit(main())
