from argparse import Namespace
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from PIL import Image, ImageDraw

from compare import compare_fixture, load_capture, verify


class VisualComparisonTests(unittest.TestCase):
    def setUp(self):
        self.directory = TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.reference = self.root / "reference"
        self.candidate = self.root / "candidate"
        self.report = self.root / "report"
        for path in (self.reference, self.candidate, self.report):
            path.mkdir()
        self.thresholds = {"minimum_ssim": 0.98, "maximum_delta_e_2000_p95": 2, "maximum_geometry_points": 1}
        self.fixture_list = self.root / "fixtures.json"
        self.fixture_list.write_text(json.dumps({"fixtures": {"example": {}}, "thresholds": self.thresholds}))

    def capture(self, directory, *, center="midnightblue", offset=0, dynamic_color="yellow", model="fixture-device"):
        image = Image.new("RGB", (96, 120), "black")
        draw = ImageDraw.Draw(image)
        draw.rectangle((16 + offset, 16, 79 + offset, 99), fill=center)
        draw.rectangle((0, 0, 27, 9), fill=dynamic_color)
        image.save(directory / "example.png")
        geometry = {"viewportPoints": [48, 60], "anchors": {"chart": [8 + offset / 2, 8, 32, 42], "clock": [0, 0, 14, 5]}}
        (directory / "example.json").write_text(json.dumps(geometry))
        environment = {"device": model, "runtime": "iOS example", "xcode": "Xcode example",
                       "appearance": "dark", "language": "en-US", "timezone": "UTC", "source_sha": "1" * 40}
        (directory / "environment.json").write_text(json.dumps(environment))

    def measure(self, config=None):
        return compare_fixture(load_capture(self.reference, "example"), load_capture(self.candidate, "example"),
                               self.report, "example", config or {}, self.thresholds)

    def test_identical_images_give_exact_ssim_and_zero_difference(self):
        self.capture(self.reference)
        self.capture(self.candidate)
        report = self.measure()
        self.assertEqual(report["ssim"], 1)
        self.assertEqual(report["delta_e_2000_max"], 0)
        self.assertEqual(report["display_scale"], 2)
        self.assertTrue(report["passed"])
        self.assertTrue((self.report / "example-overlay.png").is_file())
        self.assertTrue((self.report / "example-difference.png").is_file())

    def test_colour_change_and_geometry_shift_are_measured_independently(self):
        self.capture(self.reference)
        self.capture(self.candidate, center="firebrick", offset=4)
        report = self.measure()
        self.assertGreater(report["delta_e_2000_p95"], 2)
        self.assertEqual(report["geometry"]["chart"]["max_edge_shift_points"], 2)
        self.assertNotEqual(report["ssim"], 1)
        self.assertFalse(report["passed"])

    def test_dynamic_mask_excludes_only_the_annotated_pixels_and_ssim_neighbourhood(self):
        self.capture(self.reference)
        self.capture(self.candidate, dynamic_color="white")
        self.assertGreater(self.measure()["delta_e_2000_max"], 2)
        masked = self.measure({"dynamic_anchors": ["clock"]})
        self.assertEqual(masked["ssim"], 1)
        self.assertEqual(masked["delta_e_2000_max"], 0)
        self.assertEqual(masked["masked_pixels"], 280)
        self.assertNotIn("clock", masked["geometry"])

    def test_capture_only_rejects_missing_or_offscreen_mask(self):
        self.capture(self.candidate)
        args = Namespace(fixtures=self.fixture_list, captures=self.candidate, reference=None,
                         baseline=self.root / "unapproved", report=self.report, allow_unapproved=True)
        self.fixture_list.write_text(json.dumps({
            "fixtures": {"example": {"dynamic_anchors": ["missing"]}},
            "thresholds": self.thresholds,
        }))
        with self.assertRaisesRegex(ValueError, "missing its geometry anchor"):
            verify(args)
        self.fixture_list.write_text(json.dumps({
            "fixtures": {"example": {"dynamic_anchors": ["clock"]}},
            "thresholds": self.thresholds,
        }))
        path = self.candidate / "example.json"
        metadata = json.loads(path.read_text())
        metadata["anchors"]["clock"] = [-20, 0, 10, 5]
        path.write_text(json.dumps(metadata))
        with self.assertRaisesRegex(ValueError, "does not intersect the viewport"):
            verify(args)

    def test_strict_baseline_requires_review_and_matching_capture_profile(self):
        self.capture(self.reference)
        self.capture(self.candidate, model="other-device")
        args = Namespace(fixtures=self.fixture_list, captures=self.candidate, reference=None,
                         baseline=self.reference, report=self.report, allow_unapproved=False)
        with self.assertRaisesRegex(ValueError, "capture profiles differ"):
            verify(args)
        self.capture(self.candidate)
        with self.assertRaises(FileNotFoundError):
            verify(args)
        (self.reference / "approval.json").write_text(json.dumps({"reviewed_by": "maintainer", "source_sha": "1" * 40}))
        self.assertTrue(verify(args))

    def test_capture_only_reports_missing_baseline_explicitly(self):
        self.capture(self.candidate)
        args = Namespace(fixtures=self.fixture_list, captures=self.candidate, reference=None,
                         baseline=self.root / "unapproved", report=self.report, allow_unapproved=True)
        self.assertTrue(verify(args))
        report = json.loads((self.report / "report.json").read_text())
        self.assertEqual(report["status"], "captures-only")
        self.assertNotIn("ssim", report["screens"]["example"])
        self.assertFalse(args.baseline.exists())

    def test_raw_before_after_report_keeps_review_separate(self):
        self.capture(self.reference)
        self.capture(self.candidate, offset=6)
        args = Namespace(fixtures=self.fixture_list, captures=self.candidate, reference=self.reference,
                         baseline=None, report=self.report, allow_unapproved=False)
        self.assertTrue(verify(args))
        report = json.loads((self.report / "report.json").read_text())
        self.assertEqual(report["status"], "measured")
        self.assertFalse(report["screens"]["example"]["passed"])
        self.assertNotIn("approval", report)


if __name__ == "__main__":
    unittest.main()
