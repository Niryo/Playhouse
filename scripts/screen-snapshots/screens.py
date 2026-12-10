#!/usr/bin/env python3
"""Export focused Tart attachments or compare them with the matching GTK captures."""

import argparse
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from PIL import Image

ROOT = Path(__file__).resolve().parent
MANIFEST = ROOT / "fixtures.json"
COMPARATOR = ROOT.parent / "atom-snapshots" / "compare.py"


def export(bundle, output, fixtures, size):
    with tempfile.TemporaryDirectory(prefix="playhouse-screen-attachments-") as temporary:
        attachments = Path(temporary)
        subprocess.run(
            ["xcrun", "xcresulttool", "export", "attachments", "--path", bundle,
             "--output-path", attachments],
            check=True,
        )
        exported = json.loads((attachments / "manifest.json").read_text())
        names = {}
        for test in exported:
            for attachment in test["attachments"]:
                name = attachment.get("suggestedHumanReadableName", "")
                for fixture in fixtures:
                    if name.startswith(fixture + "_") or name in (fixture, fixture + ".png"):
                        if fixture in names:
                            raise ValueError(f"Duplicate attachment for {fixture}")
                        names[fixture] = attachments / attachment["exportedFileName"]
        if missing := set(fixtures).difference(names):
            raise ValueError(f"Missing Tart attachments: {', '.join(sorted(missing))}")
        with tempfile.TemporaryDirectory(prefix="playhouse-screen-references-") as references:
            for fixture, path in names.items():
                with Image.open(path) as image:
                    if image.size == tuple(dimension * 2 for dimension in size):
                        # A Retina Tart window has two pixels for each layout point.
                        image = image.resize(size, Image.Resampling.LANCZOS)
                    if image.size != size:
                        raise ValueError(f"{fixture}: expected canvas {size}, got {image.size}")
                    image.save(Path(references) / f"{fixture}.png")
            shutil.copytree(references, output, dirs_exist_ok=True)


def compare(artifacts, case):
    candidates = artifacts / case.removeprefix("test_")
    report = artifacts / "comparison"
    result = subprocess.run(
        [sys.executable, COMPARATOR, "--manifest", MANIFEST, "--reference", ROOT / "macos",
         "--candidate", candidates, "--output", report],
        check=False,
    )
    if not (report / "results.json").exists():
        return result.returncode
    for pair in sorted(report.iterdir()):
        mac, linux = pair / "macos.png", pair / "linux.png"
        if not (mac.is_file() and linux.is_file()):
            continue
        with Image.open(mac) as reference, Image.open(linux) as candidate:
            if reference.size != candidate.size:
                continue
            gap = 12
            canvas = Image.new("RGB", (reference.width * 2 + gap, reference.height), "#777777")
            canvas.paste(reference, (0, 0))
            canvas.paste(candidate, (reference.width + gap, 0))
            canvas.save(pair / "side-by-side.png")
    return result.returncode


def main():
    manifest = json.loads(MANIFEST.read_text())
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    tart = commands.add_parser("export")
    tart.add_argument("xcresult", type=Path)
    tart.add_argument("output", type=Path)
    docker = commands.add_parser("compare")
    docker.add_argument("artifacts", type=Path)
    args = parser.parse_args()
    if args.command == "export":
        export(args.xcresult, args.output, [entry["id"] for entry in manifest["fixtures"]], tuple(manifest["size"]))
        return 0
    return compare(args.artifacts, manifest["case"])


if __name__ == "__main__":
    raise SystemExit(main())
