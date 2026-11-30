"""Calibrate the comparator using a shifted shape and a color change."""

import json
from pathlib import Path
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

        self.write_shape(self.candidate, offset=1)
        status, report = self.compare("tolerance", **thresholds)
        self.assertEqual((status, report["status"]), (1, "failed"))

    def test_advisory_difference_is_reported_and_missing_capture_fails(self):
        status, report = self.compare("advisory", reason="Different rasterizers")
        self.assertEqual((status, report["status"]), (1, "failed"))
        self.write_shape(self.candidate, offset=1)
        status, report = self.compare("advisory", reason="Different rasterizers")
        self.assertEqual((status, report["status"]), (0, "advisory"))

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


if __name__ == "__main__":
    unittest.main()
