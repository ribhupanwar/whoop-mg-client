"""End-to-end reference sideband census from CRC-valid raw notifications."""
import json
import struct
import unittest

from whoop.crc import crc16_modbus
from whoop.framing import GEN5_PROFILE, build_frame
from whoop.raw_pipeline_diagnostics import audit_capture_lines

DATA = "fd4b0005-cce1-4033-93ce-002d5875f58a"
COMMAND = "fd4b0003-cce1-4033-93ce-002d5875f58a"


def inner(position):
    payload = bytearray(112)
    payload[:2] = b"\x2f\x12"
    struct.pack_into("<IIH", payload, 3, 1000 + position, 1763000000 + position, 0)
    payload[14] = 60
    payload[15] = 1
    struct.pack_into("<H", payload, 16, 1000)
    payload[27] = (position % 16) if position < 454 else 0
    if position == 0:
        payload[27] |= 0x80
    return bytes(payload)


def wire(payload):
    raw = bytearray(build_frame(payload, GEN5_PROFILE))
    raw[4:6] = b"\x01\x00"
    raw[6:8] = crc16_modbus(bytes(raw[:6])).to_bytes(2, "little")
    return bytes(raw)


def chunk(raw, t, uuid=DATA):
    return json.dumps({"uuid": uuid, "chunk": raw.hex(), "t": t})


def mirror(payload, t):
    return json.dumps({"frame": {"uuid": DATA, "inner": payload.hex(), "t": t}})


class ReferenceSidebandCaptureTests(unittest.TestCase):
    def test_wire_only_candidate_with_fragmentation_and_mirrors(self):
        lines = []
        for pos in range(460):
            payload = inner(pos)
            raw = wire(payload)
            lines += [chunk(raw[:19], pos + 0.1), chunk(raw[19:], pos + 0.2),
                      mirror(payload, pos + 0.2)]
        audit = audit_capture_lines(lines)
        result = audit.to_summary()["v18_reference_sideband"]
        self.assertEqual(result["complete_230_byte_candidates"], 1)
        self.assertEqual(result["reference_zero_tail_matches"], 1)
        self.assertEqual(result["marker_observations"], 1)
        self.assertEqual(audit.decoded_by_route["v18"], 460)
        self.assertEqual(audit.jsonl_mirrored_frames, 460)

    def test_explicit_mirrors_alone_never_start_candidate(self):
        audit = audit_capture_lines(mirror(inner(pos), pos) for pos in range(460))
        result = audit.to_summary()["v18_reference_sideband"]
        self.assertEqual(result["marker_observations"], 0)
        self.assertEqual(result["complete_230_byte_candidates"], 0)
        self.assertEqual(audit.decoded_by_route["v18"], 460)

    def test_damaged_notification_never_bridges_candidate(self):
        damaged = bytearray(wire(b"\x30\x00\x00\x00"))
        damaged[-1] ^= 0x01
        lines = [chunk(wire(inner(pos)), pos) for pos in range(460)]
        lines[200] = chunk(bytes(damaged) + wire(inner(200)), 200)
        audit = audit_capture_lines(lines)
        result = audit.to_summary()["v18_reference_sideband"]
        self.assertEqual(result["complete_230_byte_candidates"], 0)
        self.assertEqual(result["interrupted_candidates_by_reason"]["damaged_notification"], 1)
        self.assertEqual(audit.decoded_by_route["v18"], 460)

    def test_session_and_unverified_rows_break_run_but_other_channel_does_not(self):
        rows = [chunk(wire(inner(pos)), pos) for pos in range(460)]
        for separator, reason in (
            (json.dumps({"marker": "session_start"}), "session_boundary"),
            (mirror(inner(199), 9999), "unverified_explicit_frame"),
            ("{invalid-json", "corrupt_json"),
        ):
            with self.subTest(reason=reason):
                audit = audit_capture_lines(rows[:200] + [separator] + rows[200:])
                result = audit.to_summary()["v18_reference_sideband"]
                self.assertEqual(result["complete_230_byte_candidates"], 0)
                self.assertEqual(result["interrupted_candidates_by_reason"][reason], 1)
        other = chunk(wire(inner(0)), 9999, uuid=COMMAND)
        audit = audit_capture_lines(rows[:200] + [other] + rows[200:])
        self.assertEqual(audit.v18_reference_sideband.completed, 1)
        incomplete = audit_capture_lines(rows[:200])
        self.assertEqual(incomplete.v18_reference_sideband.interruptions["capture_end"], 1)
        self.assertEqual(incomplete.v18_reference_sideband.longest_candidate_nibbles, 200)


if __name__ == "__main__":
    unittest.main()
