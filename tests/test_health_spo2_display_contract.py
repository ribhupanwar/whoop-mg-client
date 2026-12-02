"""Guard the Health Monitor against presenting an unvalidated oxygen candidate as SpO2.

This is a source-level regression guard, not a simulator UI test or physiological validation.
"""
from pathlib import Path


def test_health_monitor_never_renders_unverified_oxygen_as_percentage():
    source = (Path(__file__).resolve().parents[1] / "ios/Strap/HealthView.swift").read_text(encoding="utf-8")
    start = source.index('healthMetric("BLOOD OXYGEN (SpO₂)"')
    end = source.index('healthMetric("RHR"', start)
    oxygen_tile = source[start:end]
    assert 'value: "—"' in oxygen_tile
    assert 'unit: ""' in oxygen_tile
    assert 'nightlyOxygenCandidate.map' not in oxygen_tile
    assert 'unit: "%"' not in oxygen_tile
