"""Gen5 direction evidence must survive framing without changing legacy gates."""
import unittest
from types import SimpleNamespace

from whoop.crc import crc16_modbus
from whoop.framing import GEN4_PROFILE, GEN5_PROFILE, FrameReassembler, build_frame
from tools.revision_gate_audit import GateAudit


def wire(inner, marker=b"\x01\x00"):
    raw = bytearray(build_frame(inner, GEN5_PROFILE))
    raw[4:6] = marker
    raw[6:8] = crc16_modbus(raw[:6]).to_bytes(2, "little")
    return bytes(raw)


class WireDirectionMetadataTests(unittest.TestCase):
    def test_fragmented_mixed_direction_frames_and_legacy_equivalence(self):
        inners = [b"\x2f\x1c" + bytes([i, 0xAA]) for i in range(3)]
        markers = [b"\x01\x00", b"\x00\x01", b"\x00\x00"]
        stream = b"".join(wire(inner, marker) for inner, marker in zip(inners, markers))
        for split in range(len(stream) + 1):
            old = FrameReassembler()
            new = FrameReassembler()
            frames = new.feed_with_metadata(stream[:split]) + new.feed_with_metadata(stream[split:])
            self.assertEqual([f.inner for f in frames], old.feed(stream[:split]) + old.feed(stream[split:]))
            self.assertEqual([f.inner for f in frames], inners)
            self.assertEqual([f.direction_marker for f in frames], markers)
            self.assertEqual([f.wire_direction for f in frames], ["inbound", "outbound", "unknown"])
            self.assertEqual(new.pending, 0)
            self.assertEqual(new.dropped_bytes + new.bad_frames, 0)

    def test_failed_crc_never_returns_direction_evidence(self):
        inner = b"\x2f\x1c\x00\x00"
        for offset in (4, -1):
            damaged = bytearray(wire(inner))
            damaged[offset] ^= 1
            reader = FrameReassembler()
            frames = reader.feed_with_metadata(bytes(damaged) + wire(inner, b"\x00\x01"))
            self.assertEqual(len(frames), 1)
            self.assertEqual(frames[0].wire_direction, "outbound")
            self.assertGreater(reader.bad_frames, 0)

    def test_gen4_marker_is_not_inferred_from_payload(self):
        inner = b"\x01\x00\x2f\x1c"
        frames = FrameReassembler(GEN4_PROFILE).feed_with_metadata(build_frame(inner, GEN4_PROFILE))
        self.assertEqual(len(frames), 1)
        self.assertEqual(frames[0].inner, inner)
        self.assertIsNone(frames[0].direction_marker)
        self.assertEqual(frames[0].wire_direction, "not_applicable")

    def test_r28_census_only_counts_verified_inbound_route(self):
        inner = b"\x2f\x1c\x00\x00\x00\x00\x00\x01" + bytes(8)
        reader = FrameReassembler()
        audit = GateAudit()
        for frame in reader.feed_with_metadata(wire(inner) + wire(inner, b"\x00\x01") + wire(inner, b"\x02\x00")):
            audit.observe(SimpleNamespace(inner=frame.inner, synthetic=False,
                crc_validated=True, crc_verified=True, wire_direction=frame.wire_direction))
        self.assertEqual(audit.rejected, {28: 1})
        self.assertEqual(audit.reasons[28], {"unsupported_historical_revision_28": 1})
        self.assertEqual(audit.excluded_revision_direction[28], {"outbound": 1, "unknown": 1})
        self.assertEqual(audit.verified_by_route, {"0x2F/R28/16": 1})


if __name__ == "__main__":
    unittest.main()
