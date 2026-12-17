"""Source-level design token wiring. Rendered comparisons run on the native simulator."""
from pathlib import Path
import unittest

IOS_DIR = Path(__file__).resolve().parents[1] / "ios"


class DesignTokenWiringTests(unittest.TestCase):
    def test_shared_palette_is_used_by_both_apps(self):
        phone = (IOS_DIR / "Strap/Theme.swift").read_text(encoding="utf-8")
        watch = (IOS_DIR / "StrapWatch/StrapWatchApp.swift").read_text(encoding="utf-8")
        spec = (IOS_DIR / "project.yml").read_text(encoding="utf-8")
        self.assertIn("Shared/StrapDesign.swift", spec)
        for role in ("canvas", "surface", "text", "accent", "sleep"):
            self.assertIn(f"StrapDesign.Palette.{role}", phone)
        self.assertIn("StrapDesign.Palette", watch)

    def test_ring_and_screen_bind_to_shared_geometry(self):
        components = (IOS_DIR / "Strap/Components.swift").read_text(encoding="utf-8")
        for token in ("screenInset", "screenTop", "screenBottom", "cardInset",
                      "cardRadius", "heroRingDiameter", "ringStrokeWidth", "percentSignScale"):
            self.assertIn(f"AppLayout.{token}", components)


if __name__ == "__main__":
    unittest.main()
