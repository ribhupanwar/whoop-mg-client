"""Source contracts for independent STRAP presentation and telemetry wording."""
from pathlib import Path
import unittest

REPO_ROOT = Path(__file__).resolve().parents[1]
IOS_DIR = REPO_ROOT / "ios" / "Strap"


class StrapPresentationTests(unittest.TestCase):
    def test_bundle_has_no_extracted_product_artwork_or_commercial_fonts(self):
        assets = IOS_DIR / "Assets.xcassets"
        self.assertFalse((assets / "WhoopWordmark.imageset").exists())
        self.assertFalse((assets / "WhoopBandHardware.imageset").exists())
        self.assertEqual(list((IOS_DIR / "Fonts").glob("*.ttf")), [])
        self.assertNotIn("UIAppFonts:", (IOS_DIR.parent / "project.yml").read_text(encoding="utf-8"))

    def test_health_monitor_does_not_pass_off_oxygen_candidates_as_measurements(self):
        health = (IOS_DIR / "HealthView.swift").read_text(encoding="utf-8")
        self.assertNotIn('String(format: "≈%.0f", $0)', health)
        self.assertIn('healthMetric("BLOOD OXYGEN (SpO₂)"', health)
        start = health.index('healthMetric("BLOOD OXYGEN (SpO₂)"')
        tile = health[start:health.index('healthMetric("RHR"', start)]
        self.assertIn('value: oxygenEstimate ?? "—"', tile)
        self.assertIn('unit: "", reading: oxygen', tile)
        self.assertNotIn("nightlyOxygenCandidate", health)
        presentation = (IOS_DIR / "HealthMonitorPresentation.swift").read_text(encoding="utf-8")
        self.assertIn('reading.status == .withinRange, range.contains(value)', presentation)
        self.assertIn('reading.status == .outsideRange, !range.contains(value)', presentation)
        self.assertIn('if reading.monitorShowsPositiveDirection', presentation)
        self.assertIn('case .withinRange, .favorableDeparture: return .positive', presentation)
        self.assertIn('case .estimate, .baselinePending, .unavailable: return .neutral', presentation)
        self.assertIn('demo || updating ? HealthMonitorPresentationTone.neutral : presentation.category.tone', health)
        self.assertIn('case .positive: tint = .healthMonitorGood', health)
        self.assertIn('var mathematicalOutside: Int { favorableOutside + otherOutside }', presentation)
        self.assertIn('var compared: Int { within + favorableOutside + otherOutside }', presentation)
        for view in (health, (IOS_DIR / "HomeView.swift").read_text(encoding="utf-8"),
                     (IOS_DIR / "HealthHubView.swift").read_text(encoding="utf-8")):
            self.assertIn('HealthMonitorPresentationSummary(', view)

    def test_home_keeps_device_sync_and_score_navigation_addressable(self):
        home = (IOS_DIR / "HomeView.swift").read_text(encoding="utf-8")
        self.assertIn('Text("STRAP")', home)
        self.assertIn('                ringTrio\n', home)
        self.assertIn('                HistorySyncCard()\n', home)
        for identifier in ("home.deviceSettings", "home.score.sleep", "home.score.recovery", "home.score.strain"):
            self.assertIn(f'"{identifier}"', home)

    def test_device_erase_stays_quarantined(self):
        device = (IOS_DIR / "DeviceSettingsView.swift").read_text(encoding="utf-8")
        self.assertIn("FORCE_TRIM 0x19", device)
        self.assertIn("is quarantined", device)

    def test_home_refresh_keeps_lifecycle_and_accessibility(self):
        home = (IOS_DIR / "HomeView.swift").read_text(encoding="utf-8")
        typography = (IOS_DIR / "StrapTypography.swift").read_text(encoding="utf-8")
        self.assertIn('"home.history.refresh"', home)
        self.assertIn("HomeHistoryRefresh.isActive", home)
        self.assertIn("reduceMotion || StrapMotion.capturingFixture || !syncIsActive", home)
        self.assertIn("UIRefreshControl.appearance().tintColor = .clear", typography)


if __name__ == "__main__":
    unittest.main()
