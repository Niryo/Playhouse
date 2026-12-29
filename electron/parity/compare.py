#!/usr/bin/env python3
"""Compare Electron's screen and atom captures with the native macOS references.

The Playwright port of test_whole_screen_appearance writes <artifacts>/whole_screen_appearance/<fixture>.png
at the native fixtures' canvas and scale. This builds a comparison manifest from the parity
matrix (every visual fixture whose Electron gate is not pending, with the matrix's mode and
limits) and runs the shared comparator against scripts/screen-snapshots/macos, writing
<artifacts>/comparison/{report.html,report.md,results.json} plus a side-by-side PNG per fixture.
It fails when a compared fixture misses its gate or when any fixture, pending ones included, has
no capture; pending fixtures are captured but not compared, and listed as outstanding.

    python3 electron/parity/compare.py <artifacts>

With --atoms the runners also write <artifacts>/atom_snapshots/<fixture>.png (capture-atoms.mjs),
which it compares with scripts/atom-snapshots/macos by each atom fixture's Electron gate into
<artifacts>/comparison-atoms.
"""

import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
MATRIX = ROOT / "electron/parity/matrix.json"
SCREENS = ROOT / "scripts/screen-snapshots"
COMPARATOR = ROOT / "scripts/atom-snapshots/compare.py"
ATOMS = ROOT / "scripts/atom-snapshots/catalog-fixtures.json"
ATOM_REFERENCES = ROOT / "scripts/atom-snapshots/macos"
LIMITS = ("maxChannelDelta", "maxChangedFraction", "maxSizeDelta")


def gate(entry, linux):
    """The fixture's gate, or only a measurement on Linux where its `linuxAdvisory` says why it draws another surface."""
    if linux and entry.get("linuxAdvisory"):
        return {"comparison": "advisory", "reason": entry["linuxAdvisory"]}
    return {"comparison": entry.get("electron", "pending"), "reason": entry.get("reason", ""),
            **{key: entry[key] for key in LIMITS if key in entry}}


def manifest(matrix, screens, linux):
    fixtures = []
    for native in screens["fixtures"]:
        entry = matrix["visual"].get(native["id"], {})
        mode = entry.get("electron", "pending")
        if mode == "pending":
            continue
        fixture = {key: native[key] for key in ("id", "screen", "crop", "element", "requiresForeground") if key in native}
        fixture.update({"platforms": ["macos", "linux"], **gate(entry, linux)})
        fixtures.append(fixture)
    return fixtures


def atom_manifest(matrix, atoms):
    """The atom fixtures whose Electron gate is not pending, with the matrix's mode and limits."""
    fixtures = []
    for native in atoms["fixtures"]:
        entry = matrix["visual"].get(f"atom:{native['id']}", {})
        mode = entry.get("electron", "pending")
        if mode == "pending":
            continue
        fixture = {key: native[key] for key in ("id", "requiresForeground") if key in native}
        fixture.update({"comparison": mode, "platforms": ["macos", "linux"], "reason": entry.get("reason", "")})
        fixture.update({key: entry[key] for key in LIMITS if key in entry})
        if sys.platform == "darwin" and "macMaxChangedFraction" in entry:
            fixture["maxChangedFraction"] = min(fixture["maxChangedFraction"], entry["macMaxChangedFraction"])
        fixtures.append(fixture)
    return fixtures


def compare_atoms(matrix, artifacts):
    """Compares the atom snapshots capture-atoms.mjs wrote (--atoms) with the macOS references."""
    captures = artifacts / "atom_snapshots"
    if not captures.is_dir():
        return 0
    atoms = json.loads(ATOMS.read_text(encoding="utf-8"))
    fixtures = atom_manifest(matrix, atoms)
    if not fixtures:
        print("No Electron atom fixture is compared yet.")
        return 0
    report = artifacts / "comparison-atoms"
    with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as handle:
        json.dump({"fixtures": fixtures}, handle)
    result = subprocess.run([sys.executable, COMPARATOR, "--manifest", handle.name, "--reference", ATOM_REFERENCES,
                             "--candidate", captures, "--output", report], check=False)
    Path(handle.name).unlink()
    if (report / "results.json").exists():
        side_by_side(report)
        results = json.loads((report / "results.json").read_text())
        for item in results if isinstance(results, list) else results.get("results", []):
            print(f"atom:{item['id']}: {item['status']} · changed {item.get('changedFraction', 0):.2%} · "
                  f"visibly changed {item.get('visiblyChangedFraction', 0):.2%}")
    pending = sum(1 for name, entry in matrix["visual"].items() if name.startswith("atom:") and entry.get("electron") == "pending")
    print(f"Electron atom fixtures compared: {len(fixtures)}; pending: {pending}. Report: {report / 'report.html'}")
    return result.returncode


def side_by_side(report):
    from PIL import Image
    # The shared comparator names its candidate linux.png; here it is Electron's capture.
    for pair in sorted(path for path in report.iterdir() if path.is_dir()):
        native, electron = pair / "macos.png", pair / "linux.png"
        if not (native.is_file() and electron.is_file()):
            continue
        with Image.open(native) as reference, Image.open(electron) as candidate:
            canvas = Image.new("RGB", (reference.width + candidate.width + 12, max(reference.height, candidate.height)), "#777777")
            canvas.paste(reference, (0, 0))
            canvas.paste(candidate, (reference.width + 12, 0))
            canvas.save(pair / "side-by-side.png")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("artifacts", type=Path, help="The Playwright artifacts folder (PLAYHOUSE_ELECTRON_ARTIFACTS).")
    args = parser.parse_args()
    matrix = json.loads(MATRIX.read_text(encoding="utf-8"))
    screens = json.loads((SCREENS / "fixtures.json").read_text(encoding="utf-8"))
    atom_status = compare_atoms(matrix, args.artifacts)
    screen_status = compare_screens(matrix, screens, args.artifacts)
    return screen_status or atom_status


def compare_screens(matrix, screens, artifacts):
    captures = artifacts / screens["case"].removeprefix("test_")
    report = artifacts / "comparison"
    # Each runner compares its own captures: the Tart runner on the Mac, the Linux one in its container.
    fixtures = manifest(matrix, screens, sys.platform.startswith("linux"))
    pending = sorted(name for name, entry in matrix["visual"].items()
                     if entry.get("electron") == "pending" and not name.startswith("atom:"))
    # Only the whole-screen case captures the fixtures; a run that did not select it has nothing to compare.
    if not captures.is_dir():
        print(f"{screens['case']} did not run; no Electron screen capture to compare.")
        return 0
    # The case captures every fixture, so a missing one means it stopped early, even where no gate compares it yet.
    missing = sorted(native["id"] for native in screens["fixtures"] if not (captures / f"{native['id']}.png").is_file())
    if missing:
        print(f"{screens['case']} wrote {len(screens['fixtures']) - len(missing)} of {len(screens['fixtures'])} captures; "
              f"missing: {', '.join(missing)}. The case failed before them, or the display is too small: it captures only on one that fits "
              f"the {screens['size'][0]} × {screens['size'][1]} canvas with room for the window frame "
              "(Tart: PLAYHOUSE_UI_SCREEN_WIDTH=1920 PLAYHOUSE_UI_SCREEN_HEIGHT=1200; Linux: Xvfb at 1920x1200).",
              file=sys.stderr)
    if not fixtures:
        print("No Electron visual fixture is compared yet.")
        return int(bool(missing))
    with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as handle:
        json.dump({"fixtures": fixtures}, handle)
    result = subprocess.run([sys.executable, COMPARATOR, "--manifest", handle.name, "--reference", SCREENS / "macos",
                             "--candidate", captures, "--output", report], check=False)
    Path(handle.name).unlink()
    if (report / "results.json").exists():
        side_by_side(report)
        results = json.loads((report / "results.json").read_text())
        for item in results if isinstance(results, list) else results.get("results", []):
            print(f"{item['id']}: {item['status']} · changed {item.get('changedFraction', 0):.2%} · "
                  f"visibly changed {item.get('visiblyChangedFraction', 0):.2%}")
    # The comparator already reports a missing compared fixture; report the uncompared ones the same way.
    for name in sorted(set(missing) - {fixture["id"] for fixture in fixtures}):
        print(f"{name}: failed · no capture")
    print(f"Electron fixtures compared: {len(fixtures)}; pending ports: {len(pending)} screen fixtures; "
          f"captured: {len(screens['fixtures']) - len(missing)} of {len(screens['fixtures'])}.")
    return result.returncode or int(bool(missing))


if __name__ == "__main__":
    raise SystemExit(main())
