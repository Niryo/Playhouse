"""Calibrate the comparator using a shifted shape and a color change."""

import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

from PIL import Image, ImageDraw


class AtomSnapshotComparisonTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        directory = Path(scratch.name)
        self.reference = directory / "mac"
        self.candidate = directory / "linux"
        self.output = directory / "results"
        for path in (self.reference, self.candidate):
            path.mkdir()
        self.manifest = directory / "manifest.json"
        self.write_shape(self.reference)

    @staticmethod
    def write_shape(directory, offset=0, color="#334455"):
        image = Image.new("RGB", (16, 16), "#fefefe")
        ImageDraw.Draw(image).rectangle((3 + offset, 4, 10 + offset, 9), fill=color)
        image.save(directory / "divider.light.1x.png")

    def compare(self, mode="exact", **options):
        self.manifest.write_text(json.dumps({
            "fixtures": [{"id": "divider.light.1x", "comparison": mode, "platforms": ["macos", "linux"], **options}]
        }), encoding="utf-8")
        result = subprocess.run([
            sys.executable, str(Path(__file__).with_name("compare.py")),
            "--manifest", str(self.manifest),
            "--reference", str(self.reference),
            "--candidate", str(self.candidate),
            "--output", str(self.output),
        ], capture_output=True, text=True, timeout=10)
        self.assertEqual(result.stderr, "")
        report = json.loads((self.output / "results.json").read_text(encoding="utf-8"))[0]
        return result.returncode, report

    def test_exact_fixture_accepts_same_pixels_and_rejects_changes(self):
        self.write_shape(self.candidate)
        status, report = self.compare()
        self.assertEqual((status, report["changedPixels"]), (0, 0))

        self.write_shape(self.candidate, offset=1)
        status, report = self.compare()
        self.assertEqual((status, report["changedPixels"]), (1, 12))

        self.write_shape(self.candidate, color="#665544")
        status, report = self.compare()
        self.assertEqual((status, report["changedPixels"]), (1, 48))
        self.assertTrue((self.output / "divider.light.1x/diff.png").is_file())

    def test_tolerance_ignores_small_delta_but_preserves_layout(self):
        thresholds = {"reason": "Calibration fixture", "maxChannelDelta": 2, "maxChangedFraction": 0}
        self.write_shape(self.candidate, color="#344454")
        status, report = self.compare("tolerance", **thresholds)
        self.assertEqual((status, report["changedPixels"], report["changedFractionAboveTolerance"]), (0, 48, 0))
        self.assertEqual(report["visiblyChangedFraction"], 0, "A one-level color change isn't a visible difference.")

        self.write_shape(self.candidate, offset=1)
        status, report = self.compare("tolerance", **thresholds)
        self.assertEqual((status, report["status"]), (1, "failed"))

    def test_advisory_difference_is_reported_and_missing_capture_fails(self):
        status, report = self.compare("advisory", reason="Different rasterizers")
        self.assertEqual((status, report["status"]), (1, "failed"))
        self.write_shape(self.candidate, offset=1)
        status, report = self.compare("advisory", reason="Different rasterizers")
        self.assertEqual((status, report["status"]), (0, "advisory"))

    def test_foreground_requirement_rejects_a_blank_capture_inside_the_pixel_budget(self):
        options = {"reason": "Calibration fixture", "maxChannelDelta": 8, "maxChangedFraction": 0.20,
                   "requiresForeground": True}
        self.write_shape(self.candidate, offset=1)
        status, report = self.compare("tolerance", **options)
        self.assertEqual((status, report["status"]), (0, "passed"))

        Image.new("RGB", (16, 16), "#fefefe").save(self.candidate / "divider.light.1x.png")
        status, report = self.compare("tolerance", **options)
        self.assertLess(report["changedFractionAboveTolerance"], options["maxChangedFraction"])
        self.assertEqual((status, report["status"], report["reason"]),
                         (1, "failed", "The capture has no visible foreground."))

    def test_linux_selection_uses_manifest_and_requires_explained_exclusions(self):
        preview = {"id": "preview", "comparison": "advisory", "reason": "Preview", "platforms": ["macos"]}
        gated = {"id": "new-exact-fixture", "comparison": "exact", "platforms": ["macos", "linux"]}
        command = [sys.executable, str(Path(__file__).with_name("compare.py")), "--manifest", str(self.manifest), "--list-linux"]

        self.manifest.write_text(json.dumps({"fixtures": [preview, gated]}), encoding="utf-8")
        invalid = subprocess.run(command, capture_output=True, text=True, timeout=10)
        self.assertNotEqual(invalid.returncode, 0)
        self.assertIn("linuxExclusion", invalid.stderr)

        preview["linuxExclusion"] = "GTK preview unavailable"
        self.manifest.write_text(json.dumps({"fixtures": [preview, gated]}), encoding="utf-8")
        valid = subprocess.run(command, capture_output=True, text=True, timeout=10, check=True)
        self.assertEqual(valid.stdout.splitlines(), [gated["id"]])

    def test_report_lists_every_fixture_sorted_by_difference(self):
        self.write_shape(self.candidate, offset=1)
        (self.reference / "same.png").write_bytes((self.reference / "divider.light.1x.png").read_bytes())
        (self.candidate / "same.png").write_bytes((self.reference / "divider.light.1x.png").read_bytes())
        (self.reference / "missing.png").write_bytes((self.reference / "divider.light.1x.png").read_bytes())
        fixtures = [{"id": name, "comparison": "advisory", "reason": "Calibration", "platforms": ["macos", "linux"]}
                    for name in ("same", "divider.light.1x", "missing")]
        self.manifest.write_text(json.dumps({"fixtures": fixtures}), encoding="utf-8")
        subprocess.run([
            sys.executable, str(Path(__file__).with_name("compare.py")), "--manifest", str(self.manifest),
            "--reference", str(self.reference), "--candidate", str(self.candidate), "--output", str(self.output),
        ], capture_output=True, text=True, timeout=10)
        markdown = (self.output / "report.md").read_text(encoding="utf-8")
        ranked = re.findall(r"^\| \d+ \| `([^`]+)`", markdown, re.MULTILINE)
        self.assertEqual(ranked, ["missing", "divider.light.1x", "same"])
        self.assertIn("3 fixtures: 1 failed, 1 advisory, 1 passed.", markdown)
        page = (self.output / "report.html").read_text(encoding="utf-8")
        self.assertLess(page.index("<code>missing</code>"), page.index("<code>divider.light.1x</code>"))
        self.assertIn('src="divider.light.1x/diff.png"', page)

    def test_advisory_element_crop_measures_a_size_difference(self):
        Image.new("RGB", (18, 16), "#fefefe").save(self.candidate / "divider.light.1x.png")
        status, report = self.compare("advisory", reason="Element sizes differ", crop="element", element="divider")
        self.assertEqual((status, report["status"]), (0, "advisory"))
        self.assertEqual((report["referenceSize"], report["candidateSize"]), ([16, 16], [18, 16]))
        # The two columns only Linux covers, and the shape only macOS draws, are changed.
        self.assertEqual(report["changedPixels"], 2 * 16 + 48)
        with Image.open(self.output / "divider.light.1x/diff.png") as diff:
            self.assertEqual(diff.size, (18, 16))

        status, report = self.compare("advisory", reason="Window captures", crop="window")
        self.assertEqual((status, report["reason"]), (1, "Capture dimensions differ."))
        with self.assertRaises(AssertionError):
            self.compare("advisory", reason="No element", crop="element")

    def test_tolerance_element_crop_allows_a_bounded_size_difference(self):
        # Linux draws the same shape two columns wider: within maxSizeDelta it is compared, and
        # the columns only Linux covers count against the tolerance.
        image = Image.new("RGB", (18, 16), "#fefefe")
        ImageDraw.Draw(image).rectangle((3, 4, 10, 9), fill="#334455")
        image.save(self.candidate / "divider.light.1x.png")
        gated = dict(reason="Menus", crop="element", element="divider", maxChannelDelta=8)
        status, report = self.compare("tolerance", maxChangedFraction=0.15, maxSizeDelta=2, **gated)
        self.assertEqual((status, report["status"], report["changedPixels"]), (0, "passed", 2 * 16))
        status, report = self.compare("tolerance", maxChangedFraction=0.05, maxSizeDelta=2, **gated)
        self.assertEqual((status, report["status"]), (1, "failed"))
        status, report = self.compare("tolerance", maxChangedFraction=0.15, maxSizeDelta=1, **gated)
        self.assertEqual((status, report["reason"]), (1, "Capture dimensions differ."))
        status, report = self.compare("tolerance", maxChangedFraction=0.15, **gated)
        self.assertEqual((status, report["reason"]), (1, "Capture dimensions differ."))
        with self.assertRaises(AssertionError):
            self.compare("tolerance", maxChangedFraction=0.15, maxSizeDelta=2, reason="Window", crop="window", maxChannelDelta=8)

    def test_report_groups_fixtures_by_screen(self):
        shape = (self.reference / "divider.light.1x.png").read_bytes()
        self.write_shape(self.candidate, offset=1)
        for name in ("same", "other"):
            for directory in (self.reference, self.candidate):
                (directory / f"{name}.png").write_bytes(shape)
        fixtures = [{"id": name, "comparison": "advisory", "reason": "Calibration", "platforms": ["macos", "linux"],
                     "screen": screen}
                    for name, screen in (("same", "Board"), ("divider.light.1x", "Menus"), ("other", "Board"))]
        self.manifest.write_text(json.dumps({"fixtures": fixtures}), encoding="utf-8")
        subprocess.run([
            sys.executable, str(Path(__file__).with_name("compare.py")), "--manifest", str(self.manifest),
            "--reference", str(self.reference), "--candidate", str(self.candidate), "--output", str(self.output),
        ], capture_output=True, text=True, timeout=10, check=True)
        markdown = (self.output / "report.md").read_text(encoding="utf-8")
        self.assertEqual(re.findall(r"^## (.+)$", markdown, re.MULTILINE), ["Menus", "Board"])
        self.assertIn("| Menus | 1 | 4.69% | 4.69% | 4.69% |", markdown)
        self.assertIn("| Board | 2 | 0.00% | 0.00% | 0.00% |", markdown)
        page = (self.output / "report.html").read_text(encoding="utf-8")
        self.assertLess(page.index('<h2 id="menus">'), page.index('<h2 id="board">'))
        self.assertIn("<td>4.69%</td>", page)


class CatalogManifestTests(unittest.TestCase):
    def test_every_registry_atom_has_light_and_dark_fixtures(self):
        root = Path(__file__).resolve().parents[2]
        source = (root / "Playhouse/Core/Plugins/Runtime/AtomProps.swift").read_text(encoding="utf-8")
        registry = source[source.index("package enum AtomType"):]
        atoms = set(re.findall(r'case \w+ = "(\w+)"', registry[:registry.index("}")]))
        self.assertGreaterEqual(len(atoms), 30)
        manifest = json.loads((Path(__file__).with_name("catalog-fixtures.json")).read_text(encoding="utf-8"))
        themes = {}
        for fixture in manifest["fixtures"]:
            themes.setdefault(fixture.get("page") or fixture.get("atom"), set()).add(fixture["theme"])
            self.assertTrue((Path(__file__).with_name("macos") / f"{fixture['id']}.png").is_file(), fixture["id"])
        self.assertEqual({atom for atom in atoms if themes.get(atom) != {"light", "dark"}}, set())


if __name__ == "__main__":
    unittest.main()
