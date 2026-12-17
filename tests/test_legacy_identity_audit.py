"""Synthetic regression fixtures only; no private captures in the repository."""
from contextlib import closing
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest

from tools.audit_legacy_identity import ByteCensus, audit, identity, match_payload, source_candidate
from tools.replay_production_archive import SCHEMA_SQL
from whoop.framing import build_frame, GEN5_PROFILE


def v26(seq=1, epoch=1796000000):
    b = bytearray(76)
    b[0:2] = bytes([0x2F, 26])
    b[3:7] = seq.to_bytes(4, "little")
    b[7:11] = epoch.to_bytes(4, "little")
    return bytes(b)


class LegacyIdentityTests(unittest.TestCase):
    def test_matching_is_exact_and_source_scoped(self):
        p = v26()
        different = p[:-4] + bytes([1, 0, 0, 0])
        self.assertEqual(match_payload(p, [("A", p)]), ("matched", "A"))
        self.assertEqual(match_payload(p, [("A", p), ("B", p)]), ("ambiguous_source", None))
        self.assertEqual(match_payload(p, [("A", different)]), ("payload_conflict", None))
        self.assertEqual(match_payload(p, [("A", p), ("A", different)]), ("payload_conflict", None))
        self.assertEqual(match_payload(p, []), ("no_archive_identity", None))
        v21 = bytes([0x2F, 21]) + bytes(1230)
        self.assertEqual(match_payload(v21, [("A", bytes([0x2B]) + v21[1:])]), ("matched", "A"))

    def test_candidates_are_not_promoted(self):
        anchors = {"A": {identity(v26(1)), identity(v26(2)), identity(v26(3, 1796000001))}}
        self.assertEqual(source_candidate(None, anchors, False), ("candidate_needs_review", "A"))
        self.assertEqual(source_candidate("B", anchors, False), ("registry_conflict", None))
        self.assertEqual(source_candidate(None, anchors, True), ("ambiguous", None))
        self.assertEqual(source_candidate(None, {}, False), ("unattributed", None))
        self.assertEqual(source_candidate("A", anchors, False), ("durable_registry", None))

    def test_complete_position_census_keeps_constant_and_varying_bytes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            census = ByteCensus()
            a = bytearray(112)
            a[0:2] = bytes([0x2F, 18])
            a[24] = 0x40
            a[28] = 0x40
            census.observe(bytes(a), 18)
            a[24] = 0
            a[97] = 7
            census.observe(bytes(a), 18)
            report = census.report(root)
            layout = report["layouts"]["0x2F/R18/len112"]
            self.assertEqual(layout["positions"], 112)
            self.assertEqual(layout["varying_positions"], 2)
            self.assertEqual(report["v18_unknown_value_counts"]["97"], {0: 1, 7: 1})
            self.assertEqual(report["v18_relationship_counts"]["inner24_bit6_vs_inner28_bit6:equal"], 1)
            self.assertFalse(report["semantics_inferred"])

    def test_real_crc_reassembly_and_private_ledger(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            archive = root / "history.sqlite"
            with closing(sqlite3.connect(archive)) as db, db:
                db.executescript(SCHEMA_SQL)
                p = v26()
                db.execute("INSERT INTO revision_evidence VALUES(?,?,?,?,?,?)", ("A", *identity(p), p))
            caps = root / "captures"
            caps.mkdir()
            packets = [v26(), v26(2), bytes([0x2F, 28]) + bytes(14),
                       bytes([0x33, 1, 2, 3]), bytes([0x55, 1, 2, 3])]
            rows = []
            for inner in packets:
                frame = build_frame(inner, GEN5_PROFILE)
                rows.append({"uuid": "history", "chunk": frame[:9].hex()})
                rows.append({"uuid": "history", "chunk": frame[9:].hex()})
                rows.append({"frame": {"uuid": "history", "inner": inner.hex()}})
            rows.append({"frame": {"uuid": "history", "inner": v26(3).hex()}})
            (caps / "capture.jsonl").write_text(
                "\n".join(map(json.dumps, rows)) + "\n", encoding="utf-8")
            before = archive.read_bytes()
            out = root / "result"
            report = audit(archive, caps, out)
            self.assertEqual(report["packet_types_wire_verified"]["0x33"], 1)
            self.assertEqual(report["packet_types_wire_verified"]["0x34"], 0)
            self.assertEqual(report["packet_types_wire_verified"]["0x55"], 1)
            self.assertEqual(report["crc_provenance"]["wire_crc_verified"], 5)
            self.assertEqual(report["crc_provenance"]["asserted_only"], 1)
            self.assertEqual(report["retained_unique_sensor_payloads"], 5)
            self.assertEqual(report["unique_payloads_by_revision"]["26"], {"matched": 1, "no_archive_identity": 1})
            self.assertEqual(report["source_attribution_promoted"], 0)
            self.assertEqual(report["identity_coverage"]["26"]["identities_without_archive_match"], 1)
            self.assertEqual(before, archive.read_bytes())
            with closing(sqlite3.connect(out / "raw-evidence.sqlite")) as ledger:
                self.assertEqual({r[0] for r in ledger.execute("SELECT raw FROM payload")}, set(packets))
            with self.assertRaises(ValueError):
                audit(archive, caps, out)


if __name__ == "__main__":
    unittest.main()
