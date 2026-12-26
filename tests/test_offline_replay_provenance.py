"""Synthetic regression receipts for offline capture reassembly provenance."""
import io
import json
import tempfile
import unittest
from pathlib import Path
from zipfile import ZipFile

from tools.v18_relationship_audit import MemberAudit, read_member, audit_archive
from whoop import compact_capture
from whoop.crc import crc16_modbus
from whoop.framing import build_frame, INBOUND_MARKER, OUTBOUND_MARKER

DATA = "fd4b0005-cce1-4033-93ce-002d5875f58a"
EVENT = "fd4b0004-cce1-4033-93ce-002d5875f58a"
# Existing committed legacy 50.44.1.0 layout. No new personal capture.
START = bytes.fromhex("313d01e82d1c6bc2150d0000004500000000000000320000002c00000001000000000000000c0006")
START_ALT = START[:21] + bytes([51, 0, 0, 0]) + START[25:]
END = bytes([0x31, 0, 2]) + bytes(21)


def wire(inner, direction=INBOUND_MARKER):
    result = bytearray(build_frame(inner))
    result[4:6] = direction
    result[6:8] = crc16_modbus(result[:6]).to_bytes(2, "little")
    return bytes(result)


def chunk(payload, route=DATA):
    return {"uuid": route, "chunk": payload.hex()}


def marker(name, firmware=None):
    value = {"marker": name}
    if firmware is not None:
        value["firmware"] = firmware
    return value


def jsonl(rows):
    return io.BytesIO(("\n".join(x if isinstance(x, str) else json.dumps(x) for x in rows) + "\n").encode())


class OfflineReplayProvenanceTests(unittest.TestCase):
    def test_known_session_boundaries_discard_partial_retain_receipt_counts(self):
        w = wire(START)
        for boundary in (
            [marker("session_end"), marker("session_start")],
            [marker("session_start")],
            [marker("session_end")],
        ):
            with self.subTest(boundary=boundary):
                seen = []
                audit = read_member(jsonl([chunk(w[:18]), *boundary, chunk(w[18:]), chunk(w)]),
                                    ".jsonl", wire_observer=lambda route, inner: seen.append(inner))
                self.assertEqual(seen, [START])
                self.assertEqual(audit.counts["wire_crc_verified"], 1)
                self.assertGreaterEqual(audit.counts["partial_wire_bytes"], 18)
                self.assertGreaterEqual(audit.counts["partial_bytes_retired_session_boundary"], 18)

    def test_annotations_do_not_split_a_verified_frame(self):
        w = wire(START)
        seen = []
        audit = read_member(jsonl([chunk(w[:18]), marker("activity_label"), chunk(w[18:])]),
                            ".jsonl", wire_observer=lambda route, inner: seen.append(inner))
        self.assertEqual(seen, [START])
        self.assertEqual(audit.counts["wire_crc_verified"], 1)
        self.assertEqual(audit.counts["partial_wire_bytes"], 0)

    def test_corrupt_json_and_nonobject_retire_all_route_partials(self):
        w = wire(START)
        for invalid in ("{incomplete", "[]", "null", {"marker": None}):
            with self.subTest(invalid=invalid):
                seen = []
                audit = read_member(jsonl([chunk(w[:18]), chunk(w[:17], EVENT),
                                            invalid, chunk(w[18:]), chunk(w[17:], EVENT),
                                            chunk(w)]), ".jsonl",
                                    wire_observer=lambda route, inner: seen.append((route, inner)))
                self.assertEqual(seen, [(DATA, START)])
                self.assertEqual(audit.counts["corrupt_lines"], 1)
                self.assertGreaterEqual(audit.counts["partial_bytes_retired_corrupt_record"], 35)

    def test_invalid_route_cannot_bridge_unknown_lost_notification(self):
        w = wire(START)
        seen = []
        audit = read_member(jsonl([chunk(w[:18]), {"chunk": "00"}, chunk(w[18:])]),
                            ".jsonl", wire_observer=lambda route, inner: seen.append(inner))
        self.assertEqual(seen, [])
        self.assertEqual(audit.counts["missing_or_invalid_route"], 1)
        self.assertGreaterEqual(audit.counts["partial_bytes_retired_unknown_route"], 18)

    def test_compact_marker_boundary_and_corrupt_marker_reset(self):
        w = wire(START)
        for payload in (b'{"marker":"session_start"}', b'{bad'):
            with self.subTest(payload=payload):
                raw = compact_capture.MAGIC
                raw += compact_capture.encode_record(compact_capture.CHUNK, DATA, 0, w[:18])
                raw += compact_capture.encode_record(compact_capture.MARKER, "", 1, payload)
                raw += compact_capture.encode_record(compact_capture.CHUNK, DATA, 2, w[18:])
                raw += compact_capture.encode_record(compact_capture.CHUNK, DATA, 3, w)
                seen = []
                audit = read_member(io.BytesIO(raw), ".strapcap",
                                    wire_observer=lambda route, inner: seen.append(inner))
                self.assertEqual(seen, [START])
                self.assertGreaterEqual(audit.counts["partial_wire_bytes"], 18)

    def test_directions_are_partitioned_without_erasing_generic_occurrences(self):
        unknown = b"\x07\x08"
        rows = [chunk(wire(START, direction)) for direction in (INBOUND_MARKER, OUTBOUND_MARKER, unknown)]
        rows.append({"frame": {"uuid": DATA, "inner": START.hex()}})
        legacy, metadata = [], []
        audit = read_member(
            jsonl(rows), ".jsonl",
            wire_observer=lambda route, inner: legacy.append((route, inner)),
            wire_frame_observer=lambda route, frame: metadata.append((route, frame.inner, frame.wire_direction)),
        )
        self.assertEqual(legacy, [(DATA, START)] * 3)
        self.assertEqual([d for _, _, d in metadata], ["inbound", "outbound", "unknown"])
        self.assertEqual(audit.counts["wire_crc_verified"], 3)
        for d in ("inbound", "outbound", "unknown"):
            self.assertEqual(audit.counts[f"wire_crc_verified_{d}"], 1)
        self.assertEqual(audit.counts["explicit_frame_rows_ignored"], 1)

    def test_firmware_conflict_and_unverified_wire_directions(self):
        incoming = chunk(wire(START))
        controls = (
            ([incoming], "wire_history_start:50.44.1.0/sp12.0.6/hw13-pcba69-opt0"),
            ([marker("session_start", "50.44.1.0"), incoming], "marker:50.44.1.0"),
            ([marker("session_start", "50.43.1.0"), incoming], "conflicting_marker_wire_firmware"),
            ([marker("session_start", "50.44.1.0"), incoming, chunk(wire(START_ALT))],
             "conflicting_marker_wire_firmware"),
            ([chunk(wire(START, OUTBOUND_MARKER))], "unverified_outbound_history_start"),
            ([chunk(wire(START, b"\x07\x08"))], "unverified_direction_history_start"),
            ([marker("session_start", "50.43.1.0"), chunk(wire(START, b"\x07\x08"))],
             "unverified_marker_wire_firmware_conflict"),
            ([marker("session_start", "50.43.1.0"), chunk(wire(START, OUTBOUND_MARKER))],
             "marker:50.43.1.0"),
            ([marker("session_start", "50.43.1.0"), marker("session_start", "50.44.1.0"), incoming],
             "mixed_markers"),
            ([marker("session_start", "50.43.1.0"), marker("session_start", "50.44.1.0"),
              chunk(wire(START_ALT))], "conflicting_marker_wire_firmware"),
        )
        for rows, expected in controls:
            with self.subTest(expected=expected):
                audit = read_member(jsonl(rows), ".jsonl")
                self.assertEqual(audit.cohort, expected)

    def test_archive_conflict_member_count_is_not_hidden_by_complete_transport(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "synthetic.zip"
            with ZipFile(path, "w") as archive:
                archive.writestr("captures/one.jsonl", jsonl([
                    marker("session_start", "50.43.1.0"), chunk(wire(START)),
                ]).read())
            report = audit_archive(path)
            self.assertTrue(report["complete"])  # transport, not firmware identity
            self.assertTrue(report["has_firmware_provenance_conflicts"])
            self.assertEqual(report["totals"]["firmware_provenance_conflicted_members"], 1)

    def test_counter_retirement_is_idempotent(self):
        audit = MemberAudit()
        w = wire(START)
        audit.chunk(DATA, b"\x00" * 10 + w[:18])
        audit.marker(marker("session_end"))
        audit.finish()
        before = dict(audit.counts)
        audit.finish()
        self.assertEqual(dict(audit.counts), before)
        self.assertEqual(audit.counts["partial_wire_bytes"], 18)
        self.assertEqual(audit.counts["dropped_wire_bytes"], 10)
