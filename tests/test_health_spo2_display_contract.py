"""Guard the Health Monitor against presenting an unvalidated oxygen candidate as SpO2.

This is a source-level regression guard, not a simulator UI test or physiological validation.
"""
import unittest
from pathlib import Path


class TestHealthSpo2DisplayContract(unittest.TestCase):
    def test_health_monitor_never_renders_unverified_oxygen_as_percentage(self):
        source = (Path(__file__).resolve().parents[1] / "ios/Strap/HealthView.swift").read_text(encoding="utf-8")
        start = source.index('healthMetric("BLOOD OXYGEN (SpO₂)"')
        end = source.index('healthMetric("RHR"', start)
        oxygen_tile = source[start:end]
        self.assertIn('value: "—"', oxygen_tile)
        self.assertIn('unit: ""', oxygen_tile)
        self.assertNotIn('nightlyOxygenCandidate.map', oxygen_tile)
        self.assertNotIn('unit: "%"', oxygen_tile)
