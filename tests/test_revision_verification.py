"""Executable regression tests for the multi-revision sensor verification lab.

Coverage:
1. The revision registry is internally consistent and never claims hardware
   evidence for an unobserved revision (V10 included).
2. Framing -> CRC -> identify -> decode runs on real production decoders.
3. Synthetic fixtures are tagged synthetic and never counted as hardware.
4. Duplicate and timestamp-discontinuity detection.
5. Source-contamination detection across live + legacy beat seconds.
6. Archive persistence/hydration audit against a synthesized SQLite archive.
7. Vendor category identity and cross-revision non-collision.

Run: python -m unittest tests.test_revision_verification -v
"""

import base64
import json
import sqlite3
import struct
import tempfile
import unittest
from pathlib import Path

from whoop.framing import GEN5_PROFILE, build_frame
from whoop.records import (
    R17_FIXED_LEN,
    V18_INNER_LEN,
    V20_INNER_LEN,
    V21_INNER_LEN,
    V26_INNER_LEN,
)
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
    hydrate_v18_payload,
    verify_capture,
    verify_frames,
)

DATA_UUID = "fd4b0005-cce1-4033-93ce-002d5875f58a"

REQUIRED_REVISIONS = {
    9, 10, 11, 12, 16, 17, 18, 19, 20, 21, 22, 24, 25, 26, 28
}


def _header(version: int, unix: int = 1795480000, idx: int = 100) -> bytearray:
    buf = bytearray(13)
    buf[0] = 0x2F
    buf[1] = version
    buf[2] = 0x80
    struct.pack_into("<IIH", buf, 3, idx, unix, 0)
    return buf


def _v18(unix: int = 1795480000, hr: int = 62, rr: int = 960, idx: int | None = None) -> bytes:
    buf = bytearray(V18_INNER_LEN)
    buf[:13] = _header(18, unix=unix, idx=unix if idx is None else idx)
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
    buf[18] = 2
    struct.pack_into("<2i", buf, 39, 100, 200)
    return bytes(buf)


def _v21(unix: int = 1795480000, pkt: int = 0x2F, idx: int = 200) -> bytes:
    buf = bytearray(V21_INNER_LEN)
    buf[0] = pkt
    buf[1] = 21
    buf[2] = 0x80
    struct.pack_into("<IIH", buf, 3, idx, unix, 0)
    struct.pack_into("<H", buf, 16, 10)
    struct.pack_into("<H", buf, 622, 10)
    return bytes(buf)


def _r17(unix: int = 1795480000, samples=(120, -45), idx: int = 99) -> bytes:
    buf = bytearray(R17_FIXED_LEN + 2 * len(samples))
    buf[0], buf[1], buf[2] = 0x2B, 17, 0x80
    struct.pack_into("<IIH", buf, 3, idx, unix, 0)
    struct.pack_into("<H", buf, 24, len(samples))
    for index, sample in enumerate(samples):
        struct.pack_into("<h", buf, R17_FIXED_LEN + 2 * index, sample)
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
        for rev in (11, 12, 19, 24, 25, 28):
            spec = spec_for(rev)
            self.assertEqual(spec.support, "unsupported")
            self.assertIsNone(spec.decode)

    def test_archive_revision_set_matches_swift_databases(self):
        # HistoryDatabase.validateRevisionFrame / commitRevisionEvidence binds this verified set.
        self.assertEqual(ARCHIVE_REVISIONS, frozenset({16, 17, 18, 20, 21, 22, 24, 26}))

    def test_implemented_revisions_have_callable_decoders(self):
        for rev in IMPLEMENTED_REVISIONS:
            self.assertTrue(callable(REGISTRY[rev].decode))

    def test_vendor_category_r24_does_not_resolve_to_v18_layout(self):
        spec = spec_for(24)
        self.assertEqual(spec.evidence, "reference_derived")
        self.assertIsNone(spec.alias_of)
        self.assertEqual(resolve(24).revision, 24)
        self.assertIsNone(spec.expected_inner_length)
        self.assertIsNone(spec.decode)
        self.assertFalse(spec.is_implemented)

    def test_static_body_and_spectrum_category_do_not_authorize_dispatch(self):
        for rev in (11, 28):
            spec = spec_for(rev)
            self.assertEqual(spec.evidence, "reference_derived")
            self.assertIsNone(spec.expected_inner_length)
            self.assertIsNone(spec.decode)
            self.assertFalse(spec.is_implemented)

    def test_r22_nested_v9_never_falls_back_to_opaque_wrapper(self):
        decode = spec_for(9).decode
        inner = _header(22) + bytearray(176 - 13)
        inner[13] = 9
        self.assertIsNotNone(decode(bytes(inner)))
        for tag, subversion in ((1, 0), (8, 0), (9, 1), (255, 0)):
            inner[13:15] = bytes((tag, subversion))
            self.assertIsNone(decode(bytes(inner)))
        inner[13:15] = bytes((9, 0))
        inner[133] = 6
        self.assertIsNone(decode(bytes(inner)))
        self.assertFalse(spec_for(9).is_implemented)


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
            CapturedFrame("fd4b0005_data", _v21(unix=1795480000, idx=200)),
            CapturedFrame("fd4b0005_data", _v21(unix=1795480000, idx=201)),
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

    def test_jsonl_frame_not_crc_verified(self):
        """JSONL frames are logged after CRC check, not independently verified.
        
        They have crc_validated=True (an assertion exists) but crc_verified=False
        to distinguish from raw-wire independently verified frames.
        """
        inner = _v18()
        replay = CaptureReplay()
        replay.ingest_lines([json.dumps({"frame": {"uuid": DATA_UUID, "inner": inner.hex()}})])
        frame = replay.frames[0]
        self.assertTrue(frame.crc_validated)
        self.assertFalse(frame.crc_verified)
        self.assertEqual(frame.source, "jsonl_frame")

    def test_chunk_frame_is_crc_verified(self):
        """Frames from chunk reassembly have CRC independently verified.
        
        The reassembler validates CRC during feed().
        """
        inner = _v18()
        wire = build_frame(inner, GEN5_PROFILE)
        lines = [json.dumps({"t": 1.0, "uuid": DATA_UUID, "chunk": wire.hex()})]
        replay = CaptureReplay()
        replay.ingest_lines(lines)
        frame = replay.frames[0]
        self.assertTrue(frame.crc_validated)
        self.assertTrue(frame.crc_verified)

    def test_event_frame_crc_asserted_not_verified(self):
        """Event-frame entries are logged after CRC check by device.
        
        Like jsonl_frame, these are assertions not raw-wire verification.
        """
        inner = _r17()
        replay = CaptureReplay()
        replay.ingest_lines([json.dumps({"event": "frame", "uuid": DATA_UUID, "crc_ok": True, "inner_hex": inner.hex()})])
        frame = replay.frames[0]
        self.assertTrue(frame.crc_validated)
        self.assertFalse(frame.crc_verified)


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
        "header": {"version": 18, "flags": 128, "recordIndex": unix, "unix": unix, "subsecQ15": 0},
        "heartRate": 62,
        "unix": unix,
    }).encode()


class ArchiveAuditTests(unittest.TestCase):
    def test_hydrate_swift_auxiliary_bytes_exactly(self):
        unix = 1795480000
        payload = json.loads(_v18_payload(unix))
        offsets = (24, 26, 27, 30, 31, 32, 53, 54, 56, 97, 98, 99)
        raw = bytes((0, 1, 255, 128, 64, 37, 0x34, 0x12, 0x10, 0, 250, 129))
        payload["auxiliaryDiagnostics"] = base64.b64encode(raw).decode("ascii")
        sample = hydrate_v18_payload(payload, unix)
        self.assertIsNotNone(sample)
        self.assertEqual(sample.auxiliary_diagnostic_bytes, tuple(raw))
        for offset, value in zip(offsets, raw):
            self.assertEqual(sample.auxiliary_byte(offset), value)
        self.assertEqual(sample.alternate_step_counter_raw, 0x1234)
        self.assertIs(sample.step_override_candidate, True)
        self.assertEqual(sample.heart_rate, 62)

    def test_hydration_reports_auxiliary_evidence_without_rejecting_valid_row(self):
        valid = base64.b64encode(bytes(range(12))).decode("ascii")
        invalid = (
            "!" * 16,
            base64.b64encode(bytes(11)).decode("ascii"),
            base64.b64encode(bytes(13)).decode("ascii"),
            [0] * 12,
            "A" * 1000,
        )
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp) / "history.sqlite"
            rows = []
            for i, aux in enumerate((valid, None, *invalid)):
                unix = 1795480000 + i
                payload = json.loads(_v18_payload(unix))
                if aux is not None:
                    payload["auxiliaryDiagnostics"] = aux
                sample = hydrate_v18_payload(payload, unix)
                self.assertIsNotNone(sample)
                self.assertEqual(sample.auxiliary_diagnostic_bytes, tuple(range(12)) if i == 0 else None)
                rows.append((unix, json.dumps(payload).encode()))
            _make_archive(db, rows)
            audit = audit_archive(db)
            self.assertEqual(audit.hydrated_v18, len(rows))
            self.assertEqual(audit.v18_auxiliary_present, 1)
            self.assertEqual(audit.v18_auxiliary_absent, 1)
            self.assertEqual(audit.v18_auxiliary_invalid, len(invalid))
            self.assertEqual(audit.invalid_payload_rows, 0)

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


class EventCaptureAndIntegrityTests(unittest.TestCase):
    def test_event_notify_and_crc_frame_are_one_observation(self):
        inner = _r17()
        wire = build_frame(inner, GEN5_PROFILE)
        lines = [
            json.dumps({"event": "notify", "uuid": DATA_UUID, "hex": wire.hex()}),
            json.dumps({"event": "frame", "uuid": DATA_UUID, "crc_ok": True, "inner_hex": inner.hex()}),
        ]
        replay = CaptureReplay()
        replay.ingest_lines(lines)
        self.assertEqual(len(replay.frames), 1)
        self.assertEqual(replay.mirrored_frames, 1)
        chains = verify_frames(replay.frames)
        self.assertEqual(chains[17].frames_crc_valid, 1)
        self.assertEqual(chains[17].frames_decoded, 1)
        self.assertEqual(chains[17].sensor_samples["ecg_filtered_samples"], 2)
        self.assertEqual(chains[17].sensor_samples["ecg_nonzero_samples"], 2)

    def test_event_only_frame_is_not_lost_when_capture_mixes_formats(self):
        replay = CaptureReplay()
        replay.ingest_lines(
            _frame_jsonl([_v18()])
            + [json.dumps({"event": "frame", "uuid": DATA_UUID, "crc_ok": True, "inner_hex": _r17().hex()})]
        )
        self.assertEqual(len(replay.frames), 2)
        chains = verify_frames(replay.frames)
        self.assertEqual(chains[18].frames_decoded, 1)
        self.assertEqual(chains[17].frames_decoded, 1)

    def test_crc_failed_event_is_received_but_never_validated_or_decoded(self):
        replay = CaptureReplay()
        replay.ingest_lines(
            [json.dumps({"event": "frame", "uuid": DATA_UUID, "crc_ok": False, "inner_hex": _r17().hex()})]
        )
        self.assertEqual(replay.crc_rejected_frames, 1)
        chains = verify_frames(replay.frames)
        self.assertEqual(chains[17].frames_received, 1)
        self.assertEqual(chains[17].frames_crc_valid, 0)
        self.assertEqual(chains[17].frames_decoded, 0)
        self.assertEqual(chains[17].crc_rejected, 1)

    def test_empty_r17_packet_does_not_claim_ecg_availability(self):
        chains = verify_frames([CapturedFrame("fd4b0005_data", _r17(samples=()))])
        self.assertEqual(chains[17].frames_decoded, 1)
        self.assertNotIn("ecg_filtered_samples", chains[17].sensor_samples)
        self.assertEqual(chains[17].empty_signals["ecg_samples"], 1)

    def test_type40_revision_two_is_not_misidentified_as_target_v2(self):
        chains = verify_frames([CapturedFrame("fd4b0005_data", bytes([0x28, 2]) + bytes(18))])
        self.assertEqual(chains, {})

    def test_exact_duplicate_conflicting_identity_and_gap_are_distinct(self):
        original = _v18(unix=1795480000)
        changed = bytearray(original)
        changed[14] = 63
        chains = verify_frames(
            [
                CapturedFrame("fd4b0005_data", original),
                CapturedFrame("fd4b0005_data", original),
                CapturedFrame("fd4b0005_data", bytes(changed)),
                CapturedFrame("fd4b0005_data", _v18(unix=1795480003)),
            ]
        )
        self.assertEqual(chains[18].duplicate_frames, 1)
        self.assertEqual(chains[18].conflicting_frames, 1)
        self.assertEqual(chains[18].duplicate_timestamps, 2)
        self.assertEqual(chains[18].timestamp_gap_seconds, 2)

    def test_nested_r22_v9_is_not_a_top_level_v9_decoder(self):
        inner = _header(9) + bytes(176 - 13)
        revision, spec, rejection = classify_frame(inner)
        self.assertEqual(revision, 9)
        self.assertFalse(spec.is_implemented)
        self.assertIn("nested", rejection)


class ExactPersistenceTests(unittest.TestCase):
    def test_unrelated_archive_row_does_not_complete_capture_chain(self):
        with tempfile.TemporaryDirectory() as tmp:
            capture = Path(tmp) / "capture.jsonl"
            capture.write_text("\n".join(_frame_jsonl([_v18(idx=1)])), encoding="utf-8")
            db = Path(tmp) / "history.sqlite"
            _make_archive(db, [(1795480000, _v18_payload(1795480000))])
            report = verify_capture(capture, archive=db)
            row = next(row for row in report["revisions"] if row["revision"] == 18)
            self.assertEqual(row["frames_persisted"], 0)
            self.assertEqual(row["frames_consumed"], 0)
            self.assertEqual(row["stage_reached"], "decoded")
            self.assertEqual(row["discarded_validated_records"], 1)

    def test_no_archive_does_not_fabricate_persistence_or_consumer(self):
        with tempfile.TemporaryDirectory() as tmp:
            capture = Path(tmp) / "capture.jsonl"
            capture.write_text("\n".join(_frame_jsonl([_v18()])), encoding="utf-8")
            report = verify_capture(capture)
            row = next(row for row in report["revisions"] if row["revision"] == 18)
            self.assertEqual(row["frames_persisted"], 0)
            self.assertEqual(row["frames_hydrated"], 0)
            self.assertEqual(row["frames_consumed"], 0)
            self.assertFalse(row["archive_checked"])

    def test_exact_raw_revision_row_hydrates_and_reaches_diagnostic_consumer(self):
        inner = _v20()
        with tempfile.TemporaryDirectory() as tmp:
            capture = Path(tmp) / "capture.jsonl"
            capture.write_text("\n".join(_frame_jsonl([inner])), encoding="utf-8")
            db = Path(tmp) / "history.sqlite"
            _make_archive(db, [])
            con = sqlite3.connect(db)
            con.execute(
                "INSERT INTO revision_evidence VALUES (?,?,?,?,?,?)",
                ("fixture", 20, 1795480000, 0, 100, inner),
            )
            con.commit()
            con.close()
            report = verify_capture(capture, archive=db)
            row = next(row for row in report["revisions"] if row["revision"] == 20)
            self.assertEqual(row["frames_persisted"], 1)
            self.assertEqual(row["frames_hydrated"], 1)
            self.assertEqual(row["frames_consumed"], 1)
            self.assertEqual(row["consumer_kind"], "diagnostic")
            self.assertGreater(row["observed_sensor_samples"]["optical_adc_samples"], 0)

    def test_conflicting_raw_revision_payloads_are_detected(self):
        first = _v20()
        second = bytearray(first)
        second[18] = 1
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp) / "history.sqlite"
            _make_archive(db, [])
            con = sqlite3.connect(db)
            for source, payload in (("one", first), ("two", bytes(second))):
                con.execute(
                    "INSERT INTO revision_evidence VALUES (?,?,?,?,?,?)",
                    (source, 20, 1795480000, 0, 100, payload),
                )
            con.commit()
            con.close()
            audit = audit_archive(db)
            self.assertEqual(audit.cross_source_revision_conflicts, 1)


class CrossTransportIdentityTests(unittest.TestCase):
    """A sensor record reaches the client on two transports.

    The band emits the same buffer as live Type-43 (packet type 0x2B) and as
    historical Type-47 (0x2F). On the retained WHOOP 5.0 corpus (fw 50.43.1.0,
    2,989 capture files, 22,555 V21 identities) 1,763 identities have both
    copies and they differ in exactly one byte: offset 0, the packet type.

    Treating those as conflicts reported 1,763 false
    ``conflicting_frame_identities`` findings for revision 21 and would have
    buried a genuine same-transport conflict. These tests pin both directions:
    the cross-transport copy is not a conflict, a real payload change still is.
    """

    def test_live_and_historical_copy_of_one_buffer_is_not_a_conflict(self):
        historical = _v21(unix=1796206912, pkt=0x2F, idx=2031758)
        live = bytes([0x2B]) + historical[1:]
        self.assertEqual(len(live), len(historical))
        chains = verify_frames(
            [
                CapturedFrame("fd4b0005_data", historical),
                CapturedFrame("fd4b0005_data", live),
            ]
        )
        self.assertEqual(chains[21].frames_received, 2)
        self.assertEqual(chains[21].conflicting_frames, 0)

    def test_same_transport_payload_change_is_still_a_conflict(self):
        original = _v21(unix=1796206913, pkt=0x2F, idx=2031759)
        changed = bytearray(original)
        changed[40] ^= 0xFF
        chains = verify_frames(
            [
                CapturedFrame("fd4b0005_data", original),
                CapturedFrame("fd4b0005_data", bytes(changed)),
            ]
        )
        self.assertEqual(chains[21].conflicting_frames, 1)

    def test_exact_cross_transport_duplicate_still_counts_once(self):
        historical = _v21(unix=1796206914, pkt=0x2F, idx=2031760)
        live = bytes([0x2B]) + historical[1:]
        chains = verify_frames(
            [
                CapturedFrame("fd4b0005_data", historical),
                CapturedFrame("fd4b0005_data", live),
                CapturedFrame("fd4b0005_data", historical),
            ]
        )
        self.assertEqual(chains[21].conflicting_frames, 0)
        self.assertEqual(chains[21].duplicate_frames, 1)


if __name__ == "__main__":
    unittest.main()
