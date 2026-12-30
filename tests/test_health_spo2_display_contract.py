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
        self.assertIn('value: oxygenEstimate ?? "—"', oxygen_tile)
        self.assertIn('unit: ""', oxygen_tile)
        self.assertNotIn('nightlyOxygenCandidate.map', oxygen_tile)
        self.assertNotIn('unit: "%"', oxygen_tile)

    def test_qualified_candidate_has_separate_unverified_presentation(self):
        root = Path(__file__).resolve().parents[1]
        source = (root / "ios/Strap/HealthView.swift").read_text(encoding="utf-8")
        model = (root / "ios/Strap/Analysis/HealthMonitor.swift").read_text(encoding="utf-8")
        presentation = (root / "ios/Strap/HealthMonitorPresentation.swift").read_text(encoding="utf-8")
        start = source.index('healthMetric("BLOOD OXYGEN (SpO₂)"')
        end = source.index('healthMetric("RHR"', start)
        tile = source[start:end]
        self.assertIn('value: oxygenEstimate ?? "—"', tile)
        self.assertIn('unit: ""', tile)
        self.assertIn('health.oxygen.estimatedValue', tile)
        self.assertIn('let oxygenEstimate = demo ? nil : HealthMonitorReadingPresentation(oxygen).valueText', source)
        # The same active presentation helper supplies the status and value;
        # the qualified candidate never enters a measured/range-positive case.
        oxygen_branch = presentation.split('if reading.vital == .oxygen {', 1)[1].split(
            '} else if reading.vital == .temperature {', 1)[0]
        self.assertIn('if let estimate = reading.roundedOxygenCandidateDisplayText', oxygen_branch)
        self.assertIn('category = .estimate', oxygen_branch)
        self.assertIn('status = "Band estimate · unverified"', oxygen_branch)
        self.assertIn('valueText = estimate', oxygen_branch)
        self.assertNotIn('category = .withinRange', oxygen_branch)
        self.assertNotIn('category = .favorableDeparture', oxygen_branch)
        self.assertIn('case .estimate, .baselinePending, .unavailable: return .neutral', presentation)
        self.assertIn('if reading.vital != .oxygen, enoughBaseline, let range', presentation)
        self.assertIn('Text(demo ? "SAMPLE" : presentation.status)', source)
        self.assertIn('oxygenCandidateForDisplay.map { String(Int($0.rounded())) }', model)
        self.assertIn('.font(StrapTypography.metric(32, weight: .bold))', source)
        self.assertIn('Blood oxygen, unverified band estimate', source)
        self.assertNotIn('unit: "%"', tile)
        self.assertIn('Band oxygen estimate:', source)
        self.assertIn('Its exact physiological meaning and accuracy are not independently validated', source)
        self.assertIn('do not use it as a measured oxygen value', source)
        # Sharing now delegates to a pure captured-snapshot formatter. Inspect
        # the actual oxygen branch rather than a removed inline implementation.
        share = presentation.split("enum HealthMonitorSharePresentation", 1)[1]
        share_oxygen = share.split("case .oxygen:", 1)[1].split("case .temperature:", 1)[0]
        self.assertIn('value = "—"', share_oxygen)
        self.assertNotIn("oxygenCandidateDisplayText", share)
        self.assertNotIn("nightlyOxygenCandidate", share)
        share_view = source.split("private var healthSummaryText: String", 1)[1].split("private func healthIcon", 1)[0]
        self.assertIn("let snapshot = monitor", share_view)
        self.assertIn("HealthMonitorSharePresentation.text(snapshot", share_view)
        self.assertNotIn("store.band.latestSleepSession", share_view)
        self.assertIn('guard vital == .oxygen, status == .candidate, value == nil, reference == nil', model)
        self.assertIn('candidate.isFinite', model)
        self.assertIn('(70...100).contains(candidate)', model)
        self.assertIn('return HealthReading(vital: vital, value: nil, status:', model)
