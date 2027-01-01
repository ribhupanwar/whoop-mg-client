import json
from pathlib import Path
import tempfile
import unittest

from PIL import Image

from verify_watch_captures import verify


class WatchCaptureValidationTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.manifest = self.root / "manifest.json"
        self.manifest.write_text(json.dumps({"not_covered": ["hardware"], "fixtures": [
            {"name": "stale-gps", "component": "WatchMetricsPage",
             "expected_values": {"pace": "—", "gps": "GPS Stale"}}
        ]}))
        self.captures = self.root / "captures"
        self.captures.mkdir()
        self.mode = "debug-simulator-shared-production-presentation"
        (self.captures / "environment.json").write_text(json.dumps({"source_sha": "head", "mode": self.mode}))
        self.receipt = {"fixture": "stale-gps", "sample": True, "mode": self.mode,
                        "screen_points": {"width": 10, "height": 12}, "screen_scale": 2,
                        "values": {"pace": "—", "gps": "GPS Stale"}}
        self.write_receipt()
        image = Image.new("RGB", (20, 24), "black")
        image.putpixel((1, 1), (255, 255, 255))
        image.save(self.captures / "stale-gps.png")

    def write_receipt(self):
        (self.captures / "stale-gps.json").write_text(json.dumps(self.receipt))

    def test_complete_capture_is_unapproved_and_records_native_viewport(self):
        result = verify(self.captures, self.manifest, "head")
        self.assertEqual(result["status"], "captures-only")
        self.assertEqual(result["screens"][0]["pixels"], [20, 24])
        self.assertEqual(result["limitations"], ["hardware"])

    def test_rejects_wrong_source_head(self):
        with self.assertRaisesRegex(ValueError, "source SHA"):
            verify(self.captures, self.manifest, "different-head")

    def test_rejects_missing_capture(self):
        (self.captures / "stale-gps.png").unlink()
        with self.assertRaisesRegex(ValueError, "coverage mismatch"):
            verify(self.captures, self.manifest, "head")

    def test_rejects_stale_gps_with_current_pace(self):
        self.receipt["values"]["pace"] = "5:51"
        self.write_receipt()
        with self.assertRaisesRegex(ValueError, "Unexpected pace"):
            verify(self.captures, self.manifest, "head")

    def test_rejects_wrong_native_viewport(self):
        self.receipt["screen_scale"] = 3
        self.write_receipt()
        with self.assertRaisesRegex(ValueError, "native viewport"):
            verify(self.captures, self.manifest, "head")

    def test_rejects_blank_simulator_image(self):
        Image.new("RGB", (20, 24), "black").save(self.captures / "stale-gps.png")
        with self.assertRaisesRegex(ValueError, "Blank"):
            verify(self.captures, self.manifest, "head")


if __name__ == "__main__":
    unittest.main()
