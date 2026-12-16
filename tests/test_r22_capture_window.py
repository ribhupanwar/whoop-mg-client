"""Boundary and band-epoch coverage regression; all fixtures synthetic."""
import json
import struct
import tempfile
import unittest
from pathlib import Path

from whoop.crc import crc16_modbus
from whoop.framing import build_frame
from whoop.revision_verification import CaptureReplay, CapturedFrame
from tools.revision_gate_audit import GateAudit

DATA = "fd4b0005-cce1-4033-93ce-002d5875f58a"
COMMAND = "fd4b0003-cce1-4033-93ce-002d5875f58a"


def inner(rev=22, epoch=1000, tag=8, subversion=0, subsec=0):
    raw = bytearray(176 if rev == 22 else 112)
    raw[:2] = bytes((47, rev))
    struct.pack_into("<IIH", raw, 3, 1, epoch, subsec)
    raw[13:15] = bytes((tag, subversion))
    return bytes(raw)


def wire(payload, marker=b"\x01\x00"):
    raw = bytearray(build_frame(payload))
    raw[4:6] = marker
    raw[6:8] = crc16_modbus(raw[:6]).to_bytes(2, "little")
    return bytes(raw)


def row(raw, uuid=DATA):
    return json.dumps({"uuid": uuid, "chunk": raw.hex()})


class R22CaptureWindowTests(unittest.TestCase):
    def test_session_and_corrupt_boundaries_never_stitch_valid_crc(self):
        payload = inner()
        raw = wire(payload)
        for separator, reason in (
            (json.dumps({"marker": "session_start"}), "session_boundary"),
            (json.dumps({"marker": "session_end"}), "session_boundary"),
            ("{bad json", "corrupt_json"),
            ("[]", "invalid_json_object"),
            (json.dumps({"uuid": DATA, "chunk": "not-hex"}), "bad_chunk_hex"),
            (json.dumps({"event": "notify", "uuid": DATA, "hex": "not-hex"}), "bad_chunk_hex"),
        ):
            with self.subTest(separator=separator):
                replay = CaptureReplay()
                replay.ingest_lines([row(raw[:19]), separator, row(raw[19:]), row(raw)])
                self.assertEqual([f.inner for f in replay.frames], [payload])
                self.assertEqual(replay.abandoned_partial_by_reason[reason], 19)
                self.assertEqual(replay.abandoned_partial_bytes, 19)

    def test_unrelated_characteristic_and_nonboundary_marker_preserve_fragment(self):
        replay = CaptureReplay()
        raw = wire(inner())
        replay.ingest_lines([row(raw[:19]), json.dumps({"uuid": COMMAND, "chunk": "bad hex"}),
                             json.dumps({"marker": "r22_peek_start"}), row(raw[19:])])
        self.assertEqual(len(replay.frames), 1)
        self.assertEqual(replay.abandoned_partial_bytes, 0)

    def test_files_do_not_share_partial_bytes_or_mirrors(self):
        payload = inner()
        raw = wire(payload)
        with tempfile.TemporaryDirectory() as tmp:
            a, b = Path(tmp) / "a.jsonl", Path(tmp) / "b.jsonl"
            a.write_text(row(raw) + "\n" + row(raw[:19]) + "\n")
            b.write_text(row(raw[19:]) + "\n" + json.dumps({"frame": {"uuid": DATA,
                         "inner": payload.hex()}}) + "\n")
            replay = CaptureReplay()
            replay.ingest_file(a)
            self.assertEqual(replay.abandoned_partial_by_reason["capture_end"], 19)
            replay.ingest_file(b)
            self.assertEqual([f.crc_verified for f in replay.frames], [True, False])
            # The orphan suffix leaves seven bytes below the header size.
            self.assertEqual(replay.abandoned_partial_by_reason["capture_end"], 26)
            self.assertEqual(replay.mirrored_frames, 0)

    def test_retired_error_counters_are_not_erased(self):
        raw = bytearray(wire(inner()))
        raw[-1] ^= 1
        replay = CaptureReplay()
        replay.ingest_lines([row(bytes(raw))])
        bad, dropped = replay.bad_frames(), replay.dropped_bytes()
        self.assertGreater(bad, 0)
        replay.ingest_record({"marker": "session_end"})
        self.assertEqual(replay.bad_frames(), bad)
        self.assertEqual(replay.dropped_bytes(), dropped)

    def test_window_scope_tag_subversion_and_boundary_inclusion(self):
        replay = CaptureReplay()
        for payload, uuid, marker in (
            (inner(18, 999), DATA, b"\x01\x00"),
            (inner(18, 1000), DATA, b"\x01\x00"),
            (inner(22, 999, 6), DATA, b"\x01\x00"),
            (inner(22, 1000, 8, 1), DATA, b"\x01\x00"),
            (inner(22, 1001, 9), DATA, b"\x00\x01"),
            (inner(22, 1001, 9), COMMAND, b"\x01\x00"),
            (inner(22, 1001, subsec=32768), DATA, b"\x01\x00"),
        ):
            replay.ingest_lines([row(wire(payload, marker), uuid)])
        replay.ingest_record({"frame": {"uuid": DATA, "inner": inner(22, 1002, 9).hex()}})
        audit = GateAudit(minimum_band_epoch=1000)
        for frame in replay.frames:
            audit.observe(frame)
        report = audit.summary(files=1, files_read=1)["r22_window_evidence"]
        self.assertEqual(report["by_revision"], {
            rev: {"structurally_accepted_observations": 2, "before_cutoff": 1,
                  "at_or_after_cutoff": 1} for rev in (18, 22)})
        self.assertEqual(report["r22_tag_subversion_by_window"], {
            "tag_6/subversion_0/before_cutoff": 1, "tag_8/subversion_1/at_or_after_cutoff": 1})
        self.assertEqual(report["excluded_observations"][22], {"direction_outbound": 1,
            "non_data_characteristic": 1, "invalid_subsec_32768": 1, "asserted_only": 1})
        self.assertFalse(report["band_clock_alignment_verified"])
        self.assertFalse(report["effective_policy_verified"])

    def test_no_cutoff_is_not_freshness_proof(self):
        audit = GateAudit()
        audit.observe(CapturedFrame("fd4b0005_data", inner(), wire_direction="inbound"))
        report = audit.summary(files=1, files_read=1)["r22_window_evidence"]
        self.assertEqual(report["by_revision"][22]["cutoff_not_supplied"], 1)
        self.assertNotIn("at_or_after_cutoff", report["by_revision"][22])
        for value in (0, -1, 0x100000000):
            with self.assertRaises(ValueError):
                GateAudit(minimum_band_epoch=value)


if __name__ == "__main__":
    unittest.main()
