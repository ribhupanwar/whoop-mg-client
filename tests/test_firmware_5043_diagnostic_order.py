"""Source contract: firmware 50.43 no-data warning must not be shadowed by generic empty sync.

A source-level guard, not an iOS simulator or hardware test.
"""
from pathlib import Path


def test_firmware_5043_no_data_diagnostic_precedes_generic_empty_sync():
    source = (Path(__file__).resolve().parents[1] / "ios/Strap/Band/BandLink.swift").read_text()
    stuck = source.index('if isStrapStuck {\n                lastMessage = "Strap transfer stopped:')
    specific = source.index('firmwareRevision?.hasPrefix("50.43.") == true', stuck)
    generic = source.index('if completed && historicalRecordFrames == 0 {', stuck)
    assert stuck < specific < generic
    assert 'this is not proof of a token issue' in source[specific:generic]
