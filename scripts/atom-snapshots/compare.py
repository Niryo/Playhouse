#!/usr/bin/env python3
"""Compare Linux atom captures with reviewed macOS PNGs."""

import argparse
import io
import json
import math
from pathlib import Path
import re

from PIL import Image, ImageChops, ImageCms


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
        if mode == "tolerance":
            delta = fixture["maxChannelDelta"]
            fraction = fixture["maxChangedFraction"]
            if type(delta) is not int or not 0 <= delta < 255:
                raise ValueError(f"{name}: maxChannelDelta must be an integer from 0 to 254")
            if type(fraction) not in (int, float) or not math.isfinite(fraction) or not 0 <= fraction < 1:
                raise ValueError(f"{name}: maxChangedFraction must be from 0 up to 1")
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
    if reference.size != candidate.size:
        return {**result, "status": "failed", "reason": "Capture dimensions differ."}

    difference = ImageChops.difference(reference, candidate)
    red, green, blue, alpha = difference.split()
    strongest_delta = ImageChops.lighter(ImageChops.lighter(red, green), ImageChops.lighter(blue, alpha))
    counts = strongest_delta.histogram()
    changed_pixels = sum(counts[1:])
    delta = fixture["maxChannelDelta"] if mode == "tolerance" else 0
    limit = fixture["maxChangedFraction"] if mode == "tolerance" else 0
    changed_fraction = sum(counts[delta + 1:]) / sum(counts)
    heatmap = strongest_delta.point([0] + [max(96, value) for value in range(1, 256)])
    Image.merge("RGB", (heatmap, Image.new("L", reference.size), Image.new("L", reference.size))).save(output / "diff.png")
    status = "passed" if changed_fraction <= limit else "failed"
    if mode == "advisory" and changed_pixels:
        status = "advisory"
    return {
        **result,
        "status": status,
        "changedPixels": changed_pixels,
        "changedFractionAboveTolerance": changed_fraction,
        "maxChannelDelta": strongest_delta.getextrema()[1],
        "reason": fixture.get("reason"),
    }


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
        results.append(result)
        print(f"{result['id']}: {result['status']}")
    (args.output / "results.json").write_text(json.dumps(results, indent=2) + "\n", encoding="utf-8")
    return int(any(result["status"] == "failed" for result in results))


if __name__ == "__main__":
    raise SystemExit(main())
