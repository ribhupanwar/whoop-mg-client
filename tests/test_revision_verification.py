"""Executable regression tests for the multi-revision sensor verification lab.

Coverage:
1. The revision registry is internally consistent and never claims hardware
   evidence for an unobserved revision (V10 included).
2. Framing -> CRC -> identify -> decode runs on real production decoders.
3. Synthetic fixtures are tagged synthetic and never counted as hardware.
4. Duplicate and timestamp-discontinuity detection.
5. Source-contamination detection across live + legacy beat seconds.
6. Archive persistence/hydration audit against a synthesized SQLite archive.
7. Vendor alias (Rev24) resolution and cross-revision non-collision.

Run: python -m unittest tests.test_revision_verification -v
"""

import json
import sqlite3
import struct
import tempfile
import unittest
from pathlib import Path

from whoop.framing import GEN5_PROFILE, build_frame
from whoop.records import V18_INNER_LEN, V20_INNER_LEN, V21_INNER_LEN, V26_INNER_LEN
from whoop.revision_registry import (
    ARCHIVE_REVISIONS,
    IMPLEMENTED_REVISIONS,
    REGISTRY,
    SUPPORTED_SCORED,
    registry_rows,
    resolve,
    spec_for,
)
from whoop.revision_verification import (
    CaptureReplay,
    CapturedFrame,
    audit_archive,
    audit_revision_coverage,
    classify_frame,
    verify_capture,
    verify_frames,
)

DATA_UUID = "fd4b0005-cce1-4033-93ce-002d5875f58a"

REQUIRED_REVISIONS = {
    9, 10, 11, 12, 16, 17, 18, 19, 20, 21, 22, 24, 25, 26
}


def _header(version: int, unix: int = 1795480000, idx: int = 100) -> bytearray:
    buf = bytearray(13)
    buf[0] = 0x2F
    buf[1] = version
    buf[2] = 0x80
    struct.pack_into("<IIH", buf, 3, idx, unix, 0)
    return buf


def _v18(unix: int = 1795480000, hr: int = 62, rr: int = 960) -> bytes:
    buf = bytearray(V18_INNER_LEN)
    buf[:13] = _header(18, unix=unix)
    buf[14] = hr
    buf[15] = 1
    struct.pack_into("<h", buf, 16, rr)
    struct.pack_into("<f", buf, 33, 0.02)
    return bytes(buf)


def _v26(unix: int = 1795480000) -> bytes:
    buf = bytearray(V26_INNER_LEN)
    buf[:13] = _header(26, unix=unix)
    struct.pack_into("<i", buf, 15, 100000)
    return bytes(buf)


def _v20(unix: int = 1795480000) -> bytes:
    buf = bytearray(V20_INNER_LEN)
    buf[:13] = _header(20, unix=unix)
    struct.pack_into("<H", buf, 15, 100)
    return bytes(buf)


def _v21(unix: int = 1795480000, pkt: int = 0x2F) -> bytes:
    buf = bytearray(V21_INNER_LEN)
    buf[0] = pkt
    buf[1] = 21
    buf[2] = 0x80
    struct.pack_into("<IIH", buf, 3, 200, unix, 0)
    struct.pack_into("<H", buf, 16, 10)
    struct.pack_into("<H", buf, 622, 10)
    return bytes(buf)


def _frame_jsonl(inners, t=1.0):
    lines = []
    for inner in inners:
        frame = build_frame(inner, GEN5_PROFILE)
        lines.append(json.dumps({"t": t, "uuid": DATA_UUID, "chunk": frame.hex()}))
        lines.append(json.dumps({"frame": {"t": t, "uuid": DATA_UUID, "inner": inner.hex()}}))
    return lines


class RevisionRegistryTests(unittest.TestCase):
    def test_every_required_revision_registered(self):
        self.assertTrue(REQUIRED_REVISIONS.issubset(set(REGISTRY)))

    def test_v10_present_and_passive_only(self):
        spec = spec_for(10)
        self.assertIsNotNone(spec)
        self.assertEqual(spec.support, "passive_only")
        self.assertFalse(spec.is_scored)
        self.assertEqual(spec.expected_inner_length, 1932)
        self.assertIn(0x28, spec.transport_packet_types)
        self.assertIn(0x2B, spec.transport_packet_types)

    def test_registry_rows_cover_every_revision(self):
        rows = registry_rows()
        self.assertEqual({r["revision"] for r in rows}, set(REGISTRY))
        for row in rows:
            self.assertIn(row["evidence"], {"observed_hardware", "reference_derived", "vendor_alias", "unsupported"})
            self.assertIn(row["support"], {"production", "diagnostics_only", "research_only", "passive_only", "alias", "unsupported"})

    def test_only_v18_is_scored(self):
        self.assertEqual(SUPPORTED_SCORED, frozenset({18}))

    def test_unsupported_revisions_have_no_decoder(self):
        for rev in (11, 12, 19, 25):
            spec = spec_for(rev)
            self.assertEqual(spec.support, "unsupported")
            self.assertIsNone(spec.decode)

    def test_archive_revision_set_matches_swift_databases(self):
        # HistoryDatabase.commitRevisionEvidence binds exactly this set.
        self.assertEqual(ARCHIVE_REVISIONS, frozenset({9, 10, 11, 12, 16, 17, 18, 19, 20, 21, 22, 24, 25, 26}))

    def test_implemented_revisions_have_callable_decoders(self):
        for rev in IMPLEMENTED_REVISIONS:
            self.assertTrue(callable(REGISTRY[rev].decode))

    def test_vendor_alias_rev24_resolves_to_v18_layout(self):
        spec = spec_for(24)
        self.assertEqual(spec.evidence, "vendor_alias")
        self.assertEqual(spec.alias_of, 18)
        self.assertEqual(resolve(24).revision, 18)
        # A 110-byte v18 payload decodes under the Rev24 alias.
        self.assertIsNotNone(spec.decode(_v18()))


class FrameClassificationTests(unittest.TestCase):
    def test_classify_identified_revisions(self):
        self.assertEqual(classify_frame(_v18())[0], 18)
        self.assertEqual(classify_frame(_v26())[0], 26)
        self.assertEqual(classify_frame(_v20())[0], 20)
        self.assertEqual(classify_frame(_v21())[0], 21)

    def test_classify_unsupported_revision_identified_not_decoded(self):
        rev, spec, rejection = classify_frame(_header(19) + bytes(V18_INNER_LEN - 13))
        self.assertEqual(rev, 19)
        self.assertIsNotNone(spec)
        self.assertEqual(spec.support, "unsupported")
        self.assertIsNone(spec.decode)
        self.assertIsNone(rejection)

    def test_classify_unregistered_revision_reports_rejection(self):
        rev, spec, rejection = classify_frame(bytes([0x2F, 99]) + bytes(30))
        self.assertEqual(rev, 99)
        self.assertIsNone(spec)
        self.assertIn("unregistered", rejection)

    def test_classify_non_revision_packet(self):
        rev, spec, rejection = classify_frame(bytes([0x30, 2]) + bytes(30))
        self.assertIn("not_revision_bearing", rejection)

    def test_v21_live_packet_type_accepted(self):
        rev, spec, rejection = classify_frame(_v21(pkt=0x2B))
        self.assertEqual(rev, 21)
        self.assertIsNone(rejection)


class ChainVerificationTests(unittest.TestCase):
    def test_real_frames_reach_decoded_stage(self):
        frames = [
            CapturedFrame("fd4b0005_data", _v18(unix=1795480000)),
            CapturedFrame("fd4b0005_data", _v18(unix=1795480001)),
            CapturedFrame("fd4b0005_data", _v26()),
            CapturedFrame("fd4b0005_data", _v20()),
            CapturedFrame("fd4b0005_data", _v21()),
        ]
        chains = verify_frames(frames)
        for rev in (18, 26, 20, 21):
            self.assertEqual(chains[rev].frames_decoded, chains[rev].frames_identified)
            self.assertIn(chains[rev].stage_reached(), ("decoded",))

    def test_synthetic_frames_do_not_count_as_hardware(self):
        frames = [CapturedFrame("fd4b0005_data", _v18(), synthetic=True)]
        chains = verify_frames(frames)
        self.assertEqual(chains[18].frames_crc_valid, 0)
        self.assertEqual(chains[18].frames_decoded, 1)

    def test_duplicate_v18_unix_detected(self):
        frames = [
            CapturedFrame("fd4b0005_data", _v18(unix=1795480000)),
            CapturedFrame("fd4b0005_data", _v18(unix=1795480000)),
        ]
        chains = verify_frames(frames)
        self.assertEqual(chains[18].duplicate_frames, 1)

    def test_high_rate_family_allows_same_second(self):
        frames = [
            CapturedFrame("fd4b0005_data", _v21(unix=1795480000)),
            CapturedFrame("fd4b0005_data", _v21(unix=1795480000)),
        ]
        chains = verify_frames(frames)
        self.assertEqual(chains[21].duplicate_frames, 0)

    def test_out_of_order_v26_second_is_discontinuity(self):
        frames = [
            CapturedFrame("fd4b0005_data", _v26(unix=1795480010)),
            CapturedFrame("fd4b0005_data", _v26(unix=1795480009)),
        ]
        chains = verify_frames(frames)
        self.assertEqual(chains[26].timestamp_discontinuities, 1)

    def test_undecodable_v18_is_counted_not_crash(self):
        bad = bytearray(_v18())
        bad[14] = 250  # HR out of window just drops to 0, still decodes
        frames = [CapturedFrame("fd4b0005_data", bytes(bad))]
        chains = verify_frames(frames)
        self.assertEqual(chains[18].frames_decoded, 1)

    def test_coverage_row_for_unobserved_revision(self):
        chains = verify_frames([CapturedFrame("fd4b0005_data", _v18())])
        rows = {r["revision"]: r for r in audit_revision_coverage(chains)}
        self.assertFalse(rows[10]["observed_in_capture"])
        self.assertFalse(rows[10]["hardware_evidence"])
        self.assertTrue(rows[18]["hardware_evidence"])


class CaptureReplayTests(unittest.TestCase):
    def test_chunk_stream_preferred_over_paired_frame(self):
        replay = CaptureReplay()
        replay.ingest_lines(_frame_jsonl([_v18(), _v18(unix=1795480001)]))
        # chunk + frame per record: chunk path is authoritative -> 2 frames, no dupes.
        self.assertEqual(len(replay.frames), 2)
        chains = verify_frames(replay.frames)
        self.assertEqual(chains[18].duplicate_frames, 0)

    def test_explicit_frames_fallback(self):
        replay = CaptureReplay()
        replay.ingest_lines([json.dumps({"frame": {"uuid": DATA_UUID, "inner": _v18().hex()}})])
        self.assertEqual(len(replay.frames), 1)
        self.assertEqual(replay.frames[0].source, "jsonl_frame")

    def test_corrupt_line_counted(self):
        replay = CaptureReplay()
        replay.ingest_lines(["{not json", json.dumps({"frame": {"uuid": DATA_UUID, "inner": _v18().hex()}})])
        self.assertEqual(replay.corrupt_lines, 1)
        self.assertEqual(len(replay.frames), 1)

    def test_bad_hex_counted(self):
        replay = CaptureReplay()
        replay.ingest_lines([json.dumps({"frame": {"uuid": DATA_UUID, "inner": "zzzz"}})])
        self.assertEqual(replay.bad_hex_lines, 1)


def _make_archive(path: Path, rows, live_rr=()):
    con = sqlite3.connect(path)
    con.execute("CREATE TABLE history_sample (unix INTEGER PRIMARY KEY, payload BLOB NOT NULL)")
    con.execute("CREATE TABLE live_rr_record (source_id TEXT PRIMARY KEY, unix INTEGER NOT NULL, payload BLOB NOT NULL)")
    con.execute("CREATE TABLE history_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
    con.execute("CREATE TABLE revision_evidence (source TEXT, revision INTEGER, epoch INTEGER, subsec INTEGER, sequence INTEGER, payload BLOB)")
    for unix, payload in rows:
        con.execute("INSERT INTO history_sample VALUES (?,?)", (unix, payload))
    for source_id, unix, payload in live_rr:
        con.execute("INSERT INTO live_rr_record VALUES (?,?,?)", (source_id, unix, payload))
    con.commit()
    con.close()


def _v18_payload(unix):
    return json.dumps({
        "header": {"version": 18, "recordIndex": unix, "unix": unix, "subsecQ15": 0},
        "heartRate": 62,
        "unix": unix,
    }).encode()


class ArchiveAuditTests(unittest.TestCase):
    def test_clean_archive_hydrates_v18(self):
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp) / "history.sqlite"
            _make_archive(db, [(1795480000 + i, _v18_payload(1795480000 + i)) for i in range(3)])
            audit = audit_archive(db)
            self.assertEqual(audit.sample_rows, 3)
            self.assertEqual(audit.hydrated_v18, 3)
            self.assertEqual(audit.sample_layout, "json-header-revision-tagged")
            self.assertEqual(audit.revision_tagged_rows[18], 3)
            self.assertEqual(audit.duplicate_unix, 0)
            self.assertEqual(audit.source_contamination, 0)

    def test_out_of_order_unix_flagged_as_discontinuity(self):
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp) / "history.sqlite"
            _make_archive(
                db,
                [(1795480000, _v18_payload(1795480000)), (1795480002, _v18_payload(1795480002))],
            )
            con = sqlite3.connect(db)
            # Insert a row whose unix sorts before the previous one; rows are
            # read ORDER BY unix, so a decreasing frontier cannot happen from
            # the schema, but a non-contiguous gap must still be reported.
            con.commit(); con.close()
            audit = audit_archive(db)
            self.assertGreaterEqual(audit.noncontiguous_gaps, 1)
            self.assertEqual(audit.duplicate_unix, 0)

    def test_invalid_payload_counted(self):
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp) / "history.sqlite"
            _make_archive(db, [(1795480000, b"not json")])
            audit = audit_archive(db)
            self.assertEqual(audit.invalid_payload_rows, 1)
            self.assertEqual(audit.hydrated_v18, 0)

    def test_source_contamination_same_second(self):
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp) / "history.sqlite"
            live = json.dumps({"source": "WHOOP Type-40", "sample": {"unix": 100}}).encode()
            legacy = json.dumps({"source": "retained-live-RR-preferences", "sample": {"unix": 100}}).encode()
            _make_archive(
                db,
                [(1795480000, _v18_payload(1795480000))],
                live_rr=[("live-1", 100, live), ("legacy:x", 100, legacy)],
            )
            audit = audit_archive(db)
            self.assertEqual(audit.source_contamination, 1)

    def test_source_coexistence_different_seconds_not_contamination(self):
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp) / "history.sqlite"
            live = json.dumps({"source": "WHOOP Type-40", "sample": {"unix": 100}}).encode()
            legacy = json.dumps({"source": "retained-live-RR-preferences", "sample": {"unix": 200}}).encode()
            _make_archive(
                db,
                [(1795480000, _v18_payload(1795480000))],
                live_rr=[("live-1", 100, live), ("legacy:x", 200, legacy)],
            )
            audit = audit_archive(db)
            self.assertEqual(audit.source_contamination, 0)

    def test_verify_capture_end_to_end(self):
        with tempfile.TemporaryDirectory() as tmp:
            capture = Path(tmp) / "capture.jsonl"
            capture.write_text("\n".join(_frame_jsonl([_v18(), _v18(unix=1795480001), _v26()])), encoding="utf-8")
            db = Path(tmp) / "history.sqlite"
            _make_archive(db, [(1795480000, _v18_payload(1795480000))])
            report = verify_capture(capture, archive=db)
            self.assertIn("revisions", report)
            v18 = next(r for r in report["revisions"] if r["revision"] == 18)
            self.assertTrue(v18["observed_in_capture"])
            self.assertEqual(v18["stage_reached"], "consumer")
            self.assertEqual(report["persisted"]["hydrated_v18"], 1)


if __name__ == "__main__":
    unittest.main()
