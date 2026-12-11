"""Archive accountability: the persistence half of the byte-utilization audit.

These tests pin the measurement that exposed the production gap: a retained
archive can hold years of decoded 1 Hz rows while ``revision_evidence`` stays
completely empty, because every non-V18 revision frame is decoded in memory and
then discarded instead of being persisted.

The auditor is deliberately aggregate-only: counts, digests and layout labels,
never payload bytes or physiological values.
"""

import sqlite3
import struct
import tempfile
import unittest
from pathlib import Path

from tools.archive_accountability import audit, payload_layout

SCHEMA = """
CREATE TABLE IF NOT EXISTS history_sample (unix INTEGER PRIMARY KEY, payload BLOB NOT NULL);
CREATE TABLE IF NOT EXISTS revision_evidence (
    source TEXT NOT NULL, revision INTEGER NOT NULL, epoch INTEGER NOT NULL,
    subsec INTEGER NOT NULL, sequence INTEGER NOT NULL, payload BLOB NOT NULL,
    PRIMARY KEY(source, revision, epoch, subsec, sequence, payload)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS live_rr_record (source_id TEXT PRIMARY KEY, unix INTEGER NOT NULL, payload BLOB NOT NULL);
CREATE TABLE IF NOT EXISTS history_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS history_sync_checkpoint (id INTEGER PRIMARY KEY, device_identifier TEXT, unknown_records INTEGER NOT NULL DEFAULT 0);
"""


def make_archive(path: Path) -> sqlite3.Connection:
    connection = sqlite3.connect(path)
    connection.executescript(SCHEMA)
    return connection


def v21(inner_type: int, unix: int, sequence: int) -> bytes:
    buf = bytearray(1232)
    buf[0] = inner_type
    buf[1] = 21
    struct.pack_into("<IIH", buf, 3, sequence, unix, 0)
    return bytes(buf)


def v18_payload(unix: int) -> bytes:
    return ('{"header":{"unix":%d,"version":18},"heartRate":61,'
            '"rrIntervalsMS":[960]}' % unix).encode()


class EmptyRevisionEvidenceTests(unittest.TestCase):
    def test_empty_revision_evidence_is_reported_as_the_persistence_gap(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "history.sqlite"
            connection = make_archive(path)
            for unix in (1795480000, 1795480001):
                connection.execute("INSERT INTO history_sample VALUES (?, ?)",
                                   (unix, v18_payload(unix)))
            connection.commit()
            connection.close()

            report = audit(str(path))
            self.assertEqual(report["rowCounts"]["revision_evidence"], 0)
            self.assertEqual(report["rowCounts"]["history_sample"], 2)
            self.assertEqual(report["revisionEvidence"]["rowsByRevision"], {})
            self.assertEqual(report["revisionEvidence"]["distinctByRevision"], {})

    def test_v18_archive_rows_are_classified_without_reading_physiology(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "history.sqlite"
            connection = make_archive(path)
            connection.execute("INSERT INTO history_sample VALUES (?, ?)",
                               (1795480000, v18_payload(1795480000)))
            connection.commit()
            connection.close()
            report = audit(str(path))
            self.assertEqual(report["historySampleLayouts"], {"type_0x7B_rev_34": 1})


class RevisionEvidenceCountTests(unittest.TestCase):
    def test_rows_and_distinct_payloads_are_counted_per_revision(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "history.sqlite"
            connection = make_archive(path)
            rows = [
                ("dev", 21, 1795480000, 0, 100, v21(0x2F, 1795480000, 100)),
                ("dev", 21, 1795480001, 0, 101, v21(0x2F, 1795480001, 101)),
                # Same primary key is impossible; a repeat of the payload with a
                # different sequence proves duplicate detection is payload based.
                ("dev", 21, 1795480000, 0, 102, v21(0x2F, 1795480000, 100)),
            ]
            connection.executemany("INSERT INTO revision_evidence VALUES (?,?,?,?,?,?)", rows)
            connection.commit()
            connection.close()

            report = audit(str(path))
            evidence = report["revisionEvidence"]
            self.assertEqual(evidence["rowsByRevision"], {"21": 3})
            self.assertEqual(evidence["distinctByRevision"], {"21": 2})
            self.assertEqual(evidence["duplicateRows"], {"21": 1})
            self.assertEqual(evidence["lengthsByRevision"], {"21": {"1232": 3}})

    def test_live_and_historical_packet_types_are_distinct_payloads(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "history.sqlite"
            connection = make_archive(path)
            connection.executemany(
                "INSERT INTO revision_evidence VALUES (?,?,?,?,?,?)",
                [
                    ("dev", 21, 1795480000, 0, 100, v21(0x2B, 1795480000, 100)),
                    ("dev", 21, 1795480000, 0, 101, v21(0x2F, 1795480000, 100)),
                ],
            )
            connection.commit()
            connection.close()
            evidence = audit(str(path))["revisionEvidence"]
            self.assertEqual(evidence["distinctByRevision"], {"21": 2})
            self.assertEqual(evidence["duplicateRows"], {})

    def test_payload_layout_labels_packet_type_and_revision_only(self):
        self.assertEqual(payload_layout(v21(0x2F, 1795480000, 1)), "type_0x2F_rev_21")
        self.assertEqual(payload_layout(b"\x2f"), "too_short")


if __name__ == "__main__":
    unittest.main()
