"""Actual SQLite source/hash shadow census regression fixtures; no production writes."""
import base64
from contextlib import closing
import hashlib
import json
import os
from pathlib import Path
import sqlite3
import struct
import subprocess
import sys
import tempfile
import tracemalloc
import unittest

from tools import source_scoped_v18_evidence as audit

T = 1_700_000_000
A, B = "private-fixture-A", "private-fixture-B"
LINK = "10000000-0000-0000-0000-000000000001"


def wire(unix=T, seq=17, phase=10, flags=0, hr=65, revision=18, packet=0x2F):
    row = bytearray(112)
    row[0:3] = bytes([packet, revision, flags])
    struct.pack_into("<IIH", row, 3, seq, unix, phase)
    row[14] = hr
    row[15] = 1
    struct.pack_into("<H", row, 16, 900)
    return bytes(row)


def stored(unix=T, seq=17, phase=10, flags=0, hr=65):
    # Only the actual saved header is consumed. Different physiological or
    # unknown fields are deliberately NEVER used to assign physical ownership.
    return json.dumps({"header": {"version": 18, "flags": flags, "recordIndex": seq,
                                  "unix": unix, "subsecQ15": phase},
                       "heartRate": hr, "rrIntervalsMS": [900]}).encode()


def receipt(source, payloads, *, capture="a.strapcap", pending=0, gaps=None, unbounded=False):
    end = bytearray(21)
    end[0] = 0x31
    end[2] = 2
    struct.pack_into("<I", end, 9, len(payloads))
    enc = lambda b: base64.b64encode(b).decode("ascii")
    return (source, json.dumps({
        "device": source, "link": LINK, "capture": capture, "epoch": 1,
        "end": enc(end), "frameDigests": [enc(h) for h in sorted(hashlib.sha256(p).digest() for p in payloads)],
        "gaps": {} if gaps is None else gaps, "unboundedGaps": unbounded,
    }).encode(), pending)


SCHEMA = """
CREATE TABLE history_sample (unix INTEGER PRIMARY KEY, payload BLOB NOT NULL);
CREATE TABLE revision_evidence (
    source TEXT NOT NULL, revision INTEGER NOT NULL, epoch INTEGER NOT NULL,
    subsec INTEGER NOT NULL, sequence INTEGER NOT NULL, payload BLOB NOT NULL,
    provenance TEXT NOT NULL DEFAULT 'runtime',
    PRIMARY KEY(source, revision, epoch, subsec, sequence, payload)
) WITHOUT ROWID;
CREATE INDEX revision_evidence_identity ON revision_evidence(revision, epoch, subsec, sequence);
CREATE TABLE revision_evidence_conflict (
    source TEXT NOT NULL, revision INTEGER NOT NULL, packet_type INTEGER NOT NULL,
    epoch INTEGER NOT NULL, subsec INTEGER NOT NULL, sequence INTEGER NOT NULL,
    first_payload_sha256 TEXT NOT NULL, conflicting_payload_sha256 TEXT NOT NULL,
    conflicting_payload BLOB NOT NULL, detected_unix INTEGER NOT NULL,
    PRIMARY KEY(source, revision, packet_type, epoch, subsec, sequence, conflicting_payload)
) WITHOUT ROWID;
CREATE TABLE history_sequence_evidence (
    device TEXT NOT NULL, sequence INTEGER NOT NULL, unix INTEGER NOT NULL, inner BLOB NOT NULL,
    PRIMARY KEY(device, sequence, unix, inner)
) WITHOUT ROWID;
CREATE TABLE history_burst_receipt (
    device TEXT PRIMARY KEY, payload BLOB NOT NULL, recovery_pending INTEGER NOT NULL
) WITHOUT ROWID;
CREATE TABLE capture_inventory (
    filename TEXT PRIMARY KEY, source TEXT, source_confidence TEXT NOT NULL DEFAULT 'unattributed',
    last_error TEXT
);
CREATE TABLE history_sync_checkpoint (id INTEGER PRIMARY KEY, device_identifier TEXT);
"""


class SourceScopedV18EvidenceTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.path = self.root / "history.sqlite"
        with closing(sqlite3.connect(self.path)) as db:
            db.executescript(SCHEMA)

    def tearDown(self):
        self.temp.cleanup()

    def write(self, sql, args=()):
        with closing(sqlite3.connect(self.path)) as db:
            db.execute(sql, args)
            db.commit()

    def primary(self, source=A, raw=None, *, unix=T, seq=17, phase=10, rev=18, provenance="runtime"):
        self.write("INSERT INTO revision_evidence VALUES (?,?,?,?,?,?,?)",
                   (source, rev, unix, phase, seq, wire(unix, seq, phase) if raw is None else raw, provenance))

    def selected(self, raw=None, unix=T):
        self.write("INSERT INTO history_sample VALUES (?,?)", (unix, stored(unix=unix) if raw is None else raw))

    def sequence(self, source=A, raw=None, *, unix=T, seq=17):
        self.write("INSERT INTO history_sequence_evidence VALUES (?,?,?,?)",
                   (source, seq, unix, wire(unix, seq) if raw is None else raw))

    def linked_receipt(self, source=A, raws=None, **kwargs):
        capture = kwargs.get("capture", "a.strapcap")
        self.write("INSERT INTO capture_inventory VALUES (?,?,?,NULL)", (capture, source, "explicit_runtime"))
        self.write("INSERT INTO history_burst_receipt VALUES (?,?,?)", receipt(source, raws or [wire()], **kwargs))

    def report(self, **kwargs):
        return audit.audit(self.path, T, T + 3, **kwargs)

    def counts(self):
        return self.report()["counts"]

    def test_source_scoped_exact_distinct_same_second_conflict_not_global_owner(self):
        # A/B header identical, differing real wire HR bytes, while the global
        # key holds only one selected JSON. Both raw variants must remain distinct.
        a, b = wire(hr=65), wire(hr=90)
        self.selected(stored(hr=65))
        self.primary(A, a)
        self.primary(B, b)
        self.sequence(A, a)
        self.sequence(B, b)
        self.linked_receipt(A, [a])
        result = self.report()
        counts = result["counts"]
        self.assertEqual(counts["global_selected_rows"], 1)
        self.assertEqual(counts["global_selected_physical_owner_unverified"], 1)
        self.assertEqual(counts["distinct_source_header_wire_variants"], 2)
        self.assertEqual(counts["seconds_with_multiple_recorded_sources"], 1)
        self.assertEqual(counts["seconds_with_different_wire_hashes_and_multiple_sources"], 1)
        self.assertEqual(counts["selected_header_multiple_recorded_sources"], 1)
        self.assertEqual(counts["selected_header_multiple_wire_variants"], 1)
        self.assertEqual(counts["runtime_variants_with_both_recorded_links"], 1)
        self.assertEqual(counts["sequence_matches_runtime_exact"], 2)
        self.assertNotIn("one_recorded_source", json.dumps(result))
        self.assertNotIn(A, json.dumps(result))
        self.assertNotIn(B, json.dumps(result))
        self.assertNotIn(str(T), json.dumps(result))
        self.assertNotIn(hashlib.sha256(a).hexdigest(), json.dumps(result))

    def test_same_wire_hash_two_sources_never_two_physical_measurements(self):
        self.selected()
        self.primary(A)
        self.primary(B)
        c = self.counts()
        self.assertEqual(c["distinct_source_header_wire_variants"], 2)
        self.assertEqual(c["seconds_with_same_wire_hash_across_sources"], 1)
        self.assertEqual(c["global_selected_physical_owner_unverified"], 1)
        self.assertNotIn("selected_header_multiple_wire_variants", c)

    def test_unknown_legacy_and_relaunch_ignore_single_current_checkpoint(self):
        self.selected()
        self.write("INSERT INTO history_sync_checkpoint VALUES (?,?)", (1, A))
        before = self.path.read_bytes()
        first = self.report()
        self.assertEqual(first["counts"]["selected_header_no_recorded_match"], 1)
        self.assertEqual(first["counts"]["global_selected_physical_owner_unverified"], 1)
        self.assertEqual(before, self.path.read_bytes())
        self.write("UPDATE history_sync_checkpoint SET device_identifier=? WHERE id=1", (B,))
        second = self.report()
        self.assertEqual(first, second)
        after = self.path.read_bytes()
        self.assertEqual(second, self.report())
        self.assertEqual(after, self.path.read_bytes())

    def test_missing_tables_stays_explicit_unknown(self):
        self.selected()
        for table in ("revision_evidence", "revision_evidence_conflict", "history_sequence_evidence",
                      "history_burst_receipt", "capture_inventory"):
            self.write(f"DROP TABLE {table}")
        result = self.report()
        self.assertEqual(result["available_tables"]["revision_evidence"], False)
        self.assertEqual(result["available_tables"]["history_burst_receipt"], False)
        self.assertEqual(result["counts"]["global_selected_physical_owner_unverified"], 1)
        self.assertEqual(result["recorded_latest_receipts"], {})
        self.assertEqual(result["counts"]["selected_header_no_recorded_match"], 1)

    def test_inferred_unknown_and_sequence_only_never_runtime(self):
        raws = [wire(hr=61), wire(hr=62), wire(hr=63)]
        self.selected()
        self.primary(A, raws[0], provenance="inferred_anchor")
        self.primary(A, raws[1], provenance="unknown_legacy")
        self.sequence(A, raws[0])
        self.sequence(A, raws[2])
        self.linked_receipt(A, raws)
        c = self.counts()
        self.assertEqual(c["primary_inferred_anchor"], 1)
        self.assertEqual(c["primary_unknown"], 1)
        self.assertEqual(c["distinct_runtime_labeled_variants"], 0)
        self.assertEqual(c["sequence_matches_nonruntime_exact"], 1)
        self.assertEqual(c["sequence_without_primary_exact"], 1)
        self.assertEqual(c["runtime_variants_with_both_recorded_links"], 0)
        self.assertEqual(c["selected_header_only_nonruntime_or_sequence_or_conflict"], 1)

    def test_missing_receipt_still_recorded_runtime_and_sequence_but_no_digest_link(self):
        self.selected()
        self.primary()
        self.sequence()
        result = self.report()
        c = result["counts"]
        self.assertEqual(c["sequence_matches_runtime_exact"], 1)
        self.assertEqual(c["runtime_variants_with_recorded_receipt_digest"], 0)
        self.assertEqual(c["runtime_variants_with_both_recorded_links"], 0)
        self.assertEqual(result["recorded_latest_receipts"], {})
        self.assertEqual(c["selected_header_one_recorded_source_only"], 1)
        self.assertEqual(c["global_selected_physical_owner_unverified"], 1)

    def test_receipt_other_source_or_other_payload_does_not_corroborate(self):
        self.primary(B)
        self.primary(A, wire(hr=71))
        self.sequence(B)
        self.sequence(A, wire(hr=71))
        self.linked_receipt(A, [wire()])
        c = self.counts()
        self.assertEqual(c["runtime_variants_with_recorded_receipt_digest"], 0)
        self.assertEqual(c["runtime_variants_with_both_recorded_links"], 0)

    def test_receipt_registry_missing_bad_source_or_inferred_label_not_linked(self):
        self.primary()
        self.sequence()
        self.write("INSERT INTO history_burst_receipt VALUES (?,?,?)", receipt(A, [wire()]))
        for registry in [None, (B, "explicit_runtime"), (A, "inferred_anchor"), (A, "verified_registry")]:
            with self.subTest(registry=registry):
                self.write("DELETE FROM capture_inventory")
                if registry:
                    self.write("INSERT INTO capture_inventory VALUES (?,?,?,NULL)", ("a.strapcap", *registry))
                result = self.report()
                self.assertEqual(result["recorded_latest_receipts"]["unbound_registry"], 1)
                self.assertEqual(result["counts"]["runtime_variants_with_both_recorded_links"], 0)

    def test_pending_gap_bearing_dirty_receipts_not_positive(self):
        self.primary()
        self.sequence()
        self.write("INSERT INTO capture_inventory VALUES (?,?,?,NULL)", ("a.strapcap", A, "explicit_runtime"))
        for fields in [{"pending": 1}, {"gaps": {"42": {}}}, {"gaps": [42, {}]}, {"unbounded": True}]:
            with self.subTest(fields=fields):
                self.write("DELETE FROM history_burst_receipt")
                self.write("INSERT INTO history_burst_receipt VALUES (?,?,?)", receipt(A, [wire()], **fields))
                result = self.report()
                self.assertEqual(result["recorded_latest_receipts"]["pending_or_gap_bearing"], 1)
                self.assertEqual(result["counts"]["runtime_variants_with_both_recorded_links"], 0)
        self.write("DELETE FROM history_burst_receipt")
        self.write("INSERT INTO history_burst_receipt VALUES (?,?,?)", receipt(A, [wire()]))
        self.write("UPDATE capture_inventory SET last_error='held'")
        self.assertEqual(self.report()["recorded_latest_receipts"]["unbound_registry"], 1)

    def test_malformed_receipt_shape_duplicate_digest_and_wrong_end_rejected(self):
        self.primary()
        self.sequence()
        self.write("INSERT INTO capture_inventory VALUES (?,?,?,NULL)", ("a.strapcap", A, "explicit_runtime"))
        valid = json.loads(receipt(A, [wire()])[1])
        for changed in [
            {"device": B}, {"frameDigests": [valid["frameDigests"][0]] * 2},
            {"end": base64.b64encode(bytes(21)).decode()}, {"link": "bad"},
            {"capture": "../a.strapcap"}, {"frameDigests": ["AA=="]}, {"epoch": True},
            {"gaps": None},
        ]:
            with self.subTest(changed=changed):
                self.write("DELETE FROM history_burst_receipt")
                self.write("INSERT INTO history_burst_receipt VALUES (?,?,0)",
                           (A, json.dumps(valid | changed).encode()))
                self.assertEqual(self.report()["recorded_latest_receipts"]["malformed"], 1)
                self.assertEqual(self.counts()["runtime_variants_with_recorded_receipt_digest"], 0)

    def test_conflict_ledger_keeps_variants_and_checks_hash_anchor(self):
        a, b = wire(hr=65, flags=0), wire(hr=81, flags=128)
        self.primary(A, a)
        self.selected()
        insert = "INSERT INTO revision_evidence_conflict VALUES (?,?,?,?,?,?,?,?,?,?)"
        self.write(insert, (A, 18, 47, T, 10, 17, hashlib.sha256(a).hexdigest(),
                            hashlib.sha256(b).hexdigest(), b, T))
        c = self.counts()
        self.assertEqual(c["linked_conflict_rows"], 1)
        self.assertEqual(c["distinct_source_header_wire_variants"], 2)
        self.assertEqual(c["seconds_with_same_source_identity_conflict"], 1)
        self.assertEqual(c["global_selected_physical_owner_unverified"], 1)
        self.write("UPDATE revision_evidence_conflict SET first_payload_sha256=?", ("a" * 64,))
        c = self.counts()
        self.assertEqual(c["unlinked_conflict_rows"], 1)
        self.assertEqual(c["seconds_with_malformed_or_unlinked_evidence"], 1)
        self.write("UPDATE revision_evidence_conflict SET conflicting_payload_sha256=?", ("b" * 64,))
        c = self.counts()
        self.assertEqual(c["malformed_conflict_rows"], 1)
        self.assertEqual(c["distinct_conflict_variants"], 0)

    def test_revision_packet_shape_and_identity_fail_closed(self):
        self.selected()
        self.primary(A, wire(revision=17), rev=17)  # outside requested V18 revision
        self.primary(A, wire(revision=17), rev=18)  # contradictory stored metadata
        self.primary(A, wire(packet=0x28))          # not historical 0x2F
        self.primary(A, wire(seq=99))              # mismatched stored header
        self.primary(A, b"short")
        self.sequence(A, wire(unix=T + 1))         # mismatched stored time
        c = self.counts()
        self.assertEqual(c["invalid_primary_rows"], 4)
        self.assertEqual(c["invalid_sequence_rows"], 1)
        self.assertEqual(c["distinct_runtime_labeled_variants"], 0)
        self.assertEqual(c["selected_header_no_recorded_match"], 1)
        self.assertEqual(c["seconds_with_malformed_or_unlinked_evidence"], 1)

    def test_selected_header_is_not_full_payload_equality(self):
        # Two different saved physiologies with same exact header deliberately
        # receive the same *header-only* disposition, not a full equality claim.
        self.primary()
        self.selected(stored(hr=65))
        first = self.report()
        self.write("UPDATE history_sample SET payload=?", (stored(hr=180),))
        self.assertEqual(first, self.report())
        self.write("UPDATE history_sample SET payload=?", (b'{"header":null}',))
        self.assertEqual(self.counts()["selected_header_invalid"], 1)

    def test_bounds_no_partial_result_source_rows_without_selected(self):
        self.primary(A, wire(unix=T+1), unix=T+1)
        self.primary(B, wire(unix=T+2), unix=T+2)
        self.selected()
        self.assertEqual(self.counts()["source_evidence_seconds_without_selected_row"], 2)
        with self.assertRaises(audit.AuditError):
            self.report(max_rows=2)
        for dates in [(T, T), (T, T+audit.MAX_WINDOW_SECONDS+1), (0, 1)]:
            with self.subTest(dates=dates), self.assertRaises(audit.AuditError):
                audit.audit(self.path, *dates)

    def test_unsafe_snapshot_sidecar_symlink_and_schema(self):
        self.selected()
        before = self.path.read_bytes()
        for suffix in ("-wal", "-shm", "-journal"):
            path = Path(str(self.path) + suffix)
            path.write_bytes(b"private")
            with self.assertRaises(audit.AuditError):
                self.report()
            self.assertEqual(path.read_bytes(), b"private")
            path.unlink()
        self.assertEqual(before, self.path.read_bytes())
        link = self.root / "alias.sqlite"
        try:
            link.symlink_to(self.path)
        except (OSError, NotImplementedError):
            pass  # Windows may prohibit symlink creation; other checks remain actual.
        else:
            with self.assertRaises(audit.AuditError):
                audit.audit(link, T, T+3)
        self.write("DROP TABLE history_sample")
        self.write("CREATE TABLE history_sample(unix INTEGER)")
        with self.assertRaises(audit.AuditError):
            self.report()

    def test_nonstrict_integer_blob_is_bounded_before_python_materialization(self):
        # Actual SQLite INTEGER affinity is not STRICT. A malicious/malformed
        # BLOB in these columns must not reach the Python driver as megabytes
        # merely to be rejected by strict_int afterward.
        large = "zeroblob(8388608)"
        self.selected()
        self.write(f"INSERT INTO revision_evidence VALUES (?,?,?,?,{large},?,?)",
                   (A, 18, T, 10, wire(), "runtime"))
        self.write(f"INSERT INTO revision_evidence VALUES (?,?,?,{large},?,?,?)",
                   (B, 18, T, 17, wire(), "runtime"))
        self.write(f"INSERT INTO history_sequence_evidence VALUES (?,{large},?,?)",
                   (A, T, wire()))
        self.write(f"INSERT INTO revision_evidence_conflict VALUES (?,?,?,?,?,{large},?,?,?,?)",
                   (A, 18, 47, T, 10, "a"*64, hashlib.sha256(wire(hr=90)).hexdigest(),
                    wire(hr=90), T))
        self.write(f"INSERT INTO history_burst_receipt VALUES (?,?,{large})",
                   (A, receipt(A, [wire()])[1]))
        tracemalloc.start()
        try:
            result = self.report()
            peak = tracemalloc.get_traced_memory()[1]
        finally:
            tracemalloc.stop()
        self.assertLess(peak, 4 * 1024 * 1024, "malformed SQLite integer allocated before row bound")
        c = result["counts"]
        self.assertEqual(c["invalid_primary_rows"], 2)
        self.assertEqual(c["invalid_sequence_rows"], 1)
        self.assertEqual(c["malformed_conflict_rows"], 1)
        self.assertEqual(result["recorded_latest_receipts"]["malformed"], 1)
        self.assertEqual(c["distinct_runtime_labeled_variants"], 0)
        self.assertEqual(c["global_selected_physical_owner_unverified"], 1)

    def test_duplicate_global_selected_rows_rejected_before_large_group_accumulation(self):
        # A malformed non-PK legacy table can present many bounded individual
        # payloads but exceed memory if the whole second is buffered first.
        self.write("DROP TABLE history_sample")
        self.write("CREATE TABLE history_sample(unix INTEGER,payload BLOB)")
        with closing(sqlite3.connect(self.path)) as db:
            db.executemany("INSERT INTO history_sample VALUES (?,zeroblob(131072))",
                           [(T,)] * 64)
            db.commit()
        tracemalloc.start()
        try:
            with self.assertRaisesRegex(audit.AuditError, "duplicate global selected row"):
                self.report()
            peak = tracemalloc.get_traced_memory()[1]
        finally:
            tracemalloc.stop()
        self.assertLess(peak, 4 * 1024 * 1024, "duplicate selected payload group buffered")

    def test_text_payload_type_cannot_evade_byte_budget(self):
        self.write("INSERT INTO history_sample VALUES (?,?)", (T, "é" * (128 * 1024)))
        self.write("INSERT INTO history_burst_receipt VALUES (?,?,0)",
                   (A, "é" * (1024 * 1024)))
        result = self.report()
        self.assertEqual(result["counts"]["selected_header_invalid"], 1)
        self.assertEqual(result["recorded_latest_receipts"]["malformed"], 1)

    def test_malformed_rtrim_provenance_is_exact_constant_before_projection(self):
        self.write("DROP TABLE revision_evidence")
        self.write("CREATE TABLE revision_evidence(source TEXT, revision INTEGER, epoch INTEGER, "
                   "subsec INTEGER, sequence INTEGER, payload BLOB, provenance TEXT COLLATE RTRIM)")
        self.primary(provenance="runtime" + " " * (8 * 1024 * 1024))
        self.sequence()
        self.linked_receipt()
        tracemalloc.start()
        try:
            result = self.report()
            peak = tracemalloc.get_traced_memory()[1]
        finally:
            tracemalloc.stop()
        self.assertLess(peak, 4 * 1024 * 1024, "RTRIM comparison returned unbounded provenance text")
        c = result["counts"]
        self.assertEqual(c["primary_unknown"], 1)
        self.assertEqual(c["distinct_runtime_labeled_variants"], 0)
        self.assertEqual(c["sequence_matches_nonruntime_exact"], 1)
        self.assertEqual(c["runtime_variants_with_both_recorded_links"], 0)

    def test_nonbinary_registry_collation_does_not_admit_alias_or_dirty_value(self):
        self.write("DROP TABLE capture_inventory")
        self.write("CREATE TABLE capture_inventory(filename TEXT COLLATE NOCASE PRIMARY KEY, "
                   "source TEXT, source_confidence TEXT COLLATE NOCASE, last_error TEXT COLLATE RTRIM)")
        self.primary()
        self.sequence()
        self.write("INSERT INTO history_burst_receipt VALUES (?,?,?)", receipt(A, [wire()]))
        for alias in [
            ("A.STRAPCAP", A, "explicit_runtime", None),
            ("a.strapcap", A, "EXPLICIT_RUNTIME", None),
            ("a.strapcap", A, "explicit_runtime", " "),
        ]:
            with self.subTest(alias=alias):
                self.write("DELETE FROM capture_inventory")
                self.write("INSERT INTO capture_inventory VALUES (?,?,?,?)", alias)
                result = self.report()
                self.assertEqual(result["recorded_latest_receipts"]["unbound_registry"], 1)
                self.assertEqual(result["counts"]["runtime_variants_with_both_recorded_links"], 0)
        self.write("DELETE FROM capture_inventory")
        self.write("INSERT INTO capture_inventory VALUES (?,?,?,NULL)", ("a.strapcap", A, "explicit_runtime"))
        self.assertEqual(self.counts()["runtime_variants_with_both_recorded_links"], 1)

    def test_cli_success_and_failure_are_aggregate_or_sanitized_only(self):
        self.selected()
        self.primary()
        script = Path(audit.__file__)
        args = [sys.executable, str(script), str(self.path), "--from-unix", str(T), "--until-unix", str(T+3)]
        before = self.path.read_bytes()
        done = subprocess.run(args, text=True, capture_output=True)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(json.loads(done.stdout), self.report())
        for value in (A, str(self.path), str(T), wire().hex()):
            self.assertNotIn(value, done.stdout)
        self.assertEqual(before, self.path.read_bytes())
        failed = subprocess.run(args + ["--max-rows", "1"], text=True, capture_output=True)
        self.assertNotEqual(failed.returncode, 0)
        self.assertEqual(failed.stdout, "")
        self.assertNotIn(str(self.path), failed.stderr)
        self.assertNotIn(A, failed.stderr)


if __name__ == "__main__":
    unittest.main()
