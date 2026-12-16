"""Direction metadata survives the capture adapter and never promotes mirrors."""
import unittest

from whoop.crc import crc16_modbus
from whoop.framing import build_frame
from whoop.revision_verification import CaptureReplay
from tools.revision_gate_audit import GateAudit

DATA = "fd4b0005-cce1-4033-93ce-002d5875f58a"


def wire(inner, marker):
    raw = bytearray(build_frame(inner))
    raw[4:6] = marker
    raw[6:8] = crc16_modbus(raw[:6]).to_bytes(2, "little")
    return bytes(raw)


class CaptureDirectionProvenanceTests(unittest.TestCase):
    def test_capture_adapter_carries_direction_without_promoting_mirrors(self):
        inner = b"\x2f\x1c\x00\x00\x00\x00\x00\x01" + bytes(8)
        replay = CaptureReplay()
        stream = wire(inner, b"\x01\x00") + wire(inner, b"\x00\x01") + wire(inner, b"\x00\x00")
        replay.ingest_record({"uuid": DATA, "chunk": stream[:17].hex()})
        replay.ingest_record({"uuid": DATA, "event": "notify", "hex": stream[17:].hex()})
        for _ in range(4):
            replay.ingest_record({"frame": {"uuid": DATA, "inner": inner.hex()}})
        self.assertEqual(replay.mirrored_frames, 3)
        self.assertEqual([f.wire_direction for f in replay.frames], ["inbound", "outbound", "unknown", None])
        self.assertEqual([f.crc_verified for f in replay.frames], [True, True, True, False])
        audit = GateAudit()
        for item in replay.frames:
            audit.observe(item)
        self.assertEqual(audit.rejected, {28: 1})
        self.assertEqual(audit.excluded_revision_direction[28], {"outbound": 1, "unknown": 1})
        self.assertEqual(audit.excluded_revision_provenance[28], {"asserted_only": 1})

    def test_explicit_crc_assertion_cannot_supply_direction(self):
        replay = CaptureReplay()
        replay.ingest_record({"uuid": DATA, "event": "frame", "crc_ok": True,
                              "inner_hex": "2f1c0000000000010000000000000000", "wire_direction": "inbound"})
        self.assertEqual(len(replay.frames), 1)
        self.assertTrue(replay.frames[0].crc_validated)
        self.assertFalse(replay.frames[0].crc_verified)
        self.assertIsNone(replay.frames[0].wire_direction)


if __name__ == "__main__":
    unittest.main()
