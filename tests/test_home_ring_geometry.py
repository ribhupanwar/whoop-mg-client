"""CI guard for the approved STRAP home score ring styling.

Source-level checks for shared geometry and typography.
"""
from pathlib import Path
import unittest

HOME = Path(__file__).resolve().parents[1] / "ios" / "Strap" / "HomeView.swift"


class HomeRingGeometryGuardTests(unittest.TestCase):
    def test_percent_sign_uses_shared_numeric_weight_and_scale(self):
        components = (HOME.parent / "Components.swift").read_text(encoding="utf-8")
        self.assertRegex(
            components,
            r'Text\("%"\)\s*\.font\(StrapTypography\.metric\(size \* AppLayout\.percentSignScale,\s*weight: weight, compactFallback: true\)\)',
            "Percent sign should share the score’s numeric weight and use the central scale.",
        )
        self.assertIn("StrapTypography.metric(size, weight: weight, compactFallback: true)", components)
        self.assertIn(r'Text("\(digits)\(sign)")', components)


    def test_primary_score_ring_stroke_and_center_font(self):
        source = HOME.read_text(encoding="utf-8")
        self.assertIn("RingView(progress: progress, color: color,", source)
        self.assertIn("size: ringSize, centerText: text,", source)
        self.assertIn("lineWidth: StrapDesign.Ring.referenceHomeStroke * StrapDesign.Ring.referenceScale(contentWidth: scoreContentWidth)", source)
        self.assertIn("centerFont: StrapDesign.Ring.referenceHomeValueSize * StrapDesign.Ring.referenceScale(contentWidth: scoreContentWidth)", source)
        self.assertIn("StrapDesign.Ring.homeDiameter(contentWidth: scoreContentWidth)", source)
        self.assertEqual(source.count("ringSize: diameter"), 3)
        tokens = (HOME.parent.parent / "Shared" / "StrapDesign.swift").read_text(encoding="utf-8")
        for name, value in [("referenceHomeDiameter", 88), ("referenceHomeStroke", 6), ("referenceHomeValueSize", 28)]:
            self.assertIn(f"static let {name}: CGFloat = {value}", tokens)

    def test_ring_row_uses_shared_spacing(self):
        source = HOME.read_text(encoding="utf-8")
        self.assertIn("HStack(spacing: StrapDesign.Ring.referenceHomeColumnSpacing)", source)
        tokens = (HOME.parent.parent / "Shared" / "StrapDesign.swift").read_text(encoding="utf-8")
        self.assertIn("static let referenceHomeColumnSpacing: CGFloat = 2", tokens)


if __name__ == "__main__":
    unittest.main()
