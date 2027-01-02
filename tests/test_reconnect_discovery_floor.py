"""Portable source-path witness, not a CoreBluetooth or native Swift replay.

Interpret the small supported automatic discovery hand-off in BandLink.
The fake clock starts after a fast failure with the remembered peripheral
disconnected. A queued advertisement arrives before the retry deadline.
The actual callback's gate placement determines whether connect is requested.
Native policy tests separately exercise cooldownWakeAction.
"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "ios/Strap/Band/BandLink.swift"


def discovery_trace(source, *, now, deadline, wake_armed=True, wants=True,
                    pairing=False, preferred="saved", discovered="saved",
                    connected=False, picker=False):
    # Limit interpretation to the callback's automatic hand-off and actual
    # final request, so unsupported source shapes fail rather than pass.
    callback = source.split("didDiscover peripheral: CBPeripheral,", 1)[1]
    callback = callback.split("func centralManager(_ central: CBCentralManager, didConnect", 1)[0]
    handoff = callback.split("guard wantsConnection, pendingPairID == nil else { return }", 1)[1]
    request = source.split("private func requestConnection(_ target: CBPeripheral)", 1)[1]
    request = request.split("private func armPendingPairDeadline()", 1)[0]
    assert "central.connect(target, options: nil)" in request
    # Keep the pre-existing picker, desired peer and single-flight gates
    # explicit; this model must not make a removed production guard pass.
    assert "if pickerMode {" in callback
    assert "if let preferredBandID, identifier != preferredBandID { return }" in handoff
    assert re.search(r"if let current = self\.peripheral,\s*current\.state == \.connecting \|\| current\.state == \.connected \{ return \}", handoff)
    if picker or not wants or pairing or (preferred and discovered != preferred) or connected:
        return ("ignored", wake_armed)
    # Only interpret side effects before the actual connection request. The
    # helper is a shared deadline gate; preserve the wake if already armed,
    # otherwise it arms one. This is not the Swift implementation itself.
    steps = [line.strip() for line in handoff.splitlines()]
    dispatch = steps.index("requestConnection(peripheral)")
    if "if deferReconnectUntilEligible() { return }" in steps[:dispatch]:
        gate = steps.index("if deferReconnectUntilEligible() { return }")
        if deadline is not None and now < deadline:
            assert gate < steps.index("central.stopScan()")
            return ("deferred", True)
        return ("connect", False)
    return ("connect", wake_armed)


class ReconnectDiscoveryFloorTests(unittest.TestCase):
    def setUp(self):
        self.source = SOURCE.read_text(encoding="utf-8")

    def test_queued_same_peer_advertisement_cannot_dial_during_cooldown(self):
        self.assertEqual(discovery_trace(self.source, now=1005, deadline=1030),
                         ("deferred", True))
        self.assertEqual(discovery_trace(self.source, now=1015, deadline=1030, wake_armed=False),
                         ("deferred", True))

    def test_deadline_or_explicit_manual_clear_allows_connection(self):
        self.assertEqual(discovery_trace(self.source, now=1030, deadline=1030),
                         ("connect", False))
        self.assertEqual(discovery_trace(self.source, now=1005, deadline=None, wake_armed=False),
                         ("connect", False))

    def test_existing_peer_and_single_flight_guards_unchanged(self):
        for flags in ({"discovered": "foreign"}, {"connected": True}, {"picker": True},
                      {"pairing": True}, {"wants": False}):
            with self.subTest(flags=flags):
                self.assertEqual(discovery_trace(self.source, now=1005, deadline=1030, **flags),
                                 ("ignored", True))


if __name__ == "__main__":
    unittest.main()
