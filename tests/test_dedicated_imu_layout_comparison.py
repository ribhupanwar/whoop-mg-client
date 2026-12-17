"""Shape comparisons are synthetic hypotheses, not decoder qualification."""
import struct
import unittest

from tools.revision_gate_audit import GateAudit, dedicated_imu_layout_comparison
from whoop.crc import crc16_modbus
from whoop.framing import build_frame
from whoop.revision_verification import CaptureReplay

DATA = "fd4b0005-cce1-4033-93ce-002d5875f58a"
COMMAND = "fd4b0003-cce1-4033-93ce-002d5875f58a"
FIRST = "inner_count_16_18"
SECOND = "inner_count_20_22"


def inner(packet=51, length=32, first=(2, 0), second=(1, 0)):
    raw = bytearray(length)
    raw[0] = packet
    if length >= 20:
        struct.pack_into("<HH", raw, 16, *first)
    if length >= 24:
        struct.pack_into("<HH", raw, 20, *second)
    return bytes(raw)


def wire(payload, marker=b"\x01\x00"):
    raw = bytearray(build_frame(payload))
    raw[4:6] = marker
    raw[6:8] = crc16_modbus(raw[:6]).to_bytes(2, "little")
    return bytes(raw)


class DedicatedIMULayoutComparisonTests(unittest.TestCase):
    def test_both_layouts_can_match_identical_padded_payload(self):
        for packet in (51, 52):
            self.assertEqual(dedicated_imu_layout_comparison(inner(packet)),
                             {FIRST: "exact_span", SECOND: "exact_span"})

    def test_exclusive_and_neither_shapes(self):
        self.assertEqual(dedicated_imu_layout_comparison(inner(second=(0, 0))),
                         {FIRST: "exact_span", SECOND: "zero_counts"})
        self.assertEqual(dedicated_imu_layout_comparison(inner(first=(0, 0))),
                         {FIRST: "zero_counts", SECOND: "exact_span"})
        self.assertEqual(dedicated_imu_layout_comparison(inner(first=(1, 0), second=(65535, 65535))),
                         {FIRST: "opaque_suffix", SECOND: "span_overflow"})

    def test_length_and_non_dedicated_routes(self):
        for length in (4, 16):
            self.assertEqual(dedicated_imu_layout_comparison(inner(length=length)),
                             {FIRST: "truncated_header", SECOND: "truncated_header"})
        self.assertEqual(dedicated_imu_layout_comparison(inner(length=20)),
                         {FIRST: "span_overflow", SECOND: "truncated_header"})
        self.assertEqual(dedicated_imu_layout_comparison(inner(length=33)),
                         {FIRST: "invalid_padded_length", SECOND: "invalid_padded_length"})
        self.assertIsNone(dedicated_imu_layout_comparison(inner(packet=43)))
        self.assertIsNone(dedicated_imu_layout_comparison(b""))

    def test_capture_provenance_and_no_decoder_promotion(self):
        replay = CaptureReplay()
        for payload, uuid, marker in (
            (inner(), DATA, b"\x01\x00"),
            (inner(52, second=(0, 0)), DATA, b"\x01\x00"),
            (inner(), DATA, b"\x00\x01"),
            (inner(), DATA, b"\x00\x00"),
            (inner(), COMMAND, b"\x01\x00"),
        ):
            replay.ingest_record({"uuid": uuid, "chunk": wire(payload, marker).hex()})
        replay.ingest_record({"uuid": DATA, "event": "frame", "crc_ok": True,
                              "inner_hex": inner(52, first=(0, 0)).hex()})
        audit = GateAudit()
        for frame in replay.frames:
            audit.observe(frame)
        report = audit.summary(files=1, files_read=1)
        result = report["dedicated_imu_layout_comparison"]
        self.assertFalse(result["body_schema_verified"])
        self.assertEqual(result["exact_span_matches"], {
            "0x33": {"both": 1}, "0x34": {FIRST + "_only": 1}})
        self.assertEqual(result["excluded_observations"], {
            "0x33": {"direction_outbound": 1, "direction_unknown": 1, "non_data_characteristic": 1},
            "0x34": {"asserted_only": 1}})
        self.assertEqual(report["accepted"], {})
        self.assertEqual(report["rejected"], {})
        self.assertEqual(result["layout_results"]["0x33"], {
            FIRST + ":exact_span": 1, SECOND + ":exact_span": 1})


if __name__ == "__main__":
    unittest.main()
