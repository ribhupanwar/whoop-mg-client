import sqlite3
import struct
import unittest

from whoop.research_pip_parity import summarize_pip_ring_parity


class PIPRingParityTests(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        self.db.executescript("""
            CREATE TABLE revision_evidence (
              source TEXT, revision INTEGER, epoch INTEGER, subsec INTEGER,
              sequence INTEGER, payload BLOB);
            CREATE TABLE revision_evidence_conflict (
              source TEXT, revision INTEGER, packet_type INTEGER, epoch INTEGER,
              subsec INTEGER, sequence INTEGER);
        """)
        self.seq = 0

    def add(self, rev, key, *, processing=1, delta=0, source="A", subversion=0,
            tail=0, conflict=False, frac=0):
        self.seq += 1
        block = bytearray(68)
        struct.pack_into("<IHH", block, 0, key, frac, 3)
        block[12] = delta
        block[67] = processing
        raw = bytearray(176 if rev == 22 else 76)
        raw[:2] = bytes((47, rev))
        struct.pack_into("<IIH", raw, 3, self.seq, key + 100 if rev == 22 else key, 0)
        if rev == 22:
            raw[13:15] = bytes((5, subversion))
            raw[15:83] = block
            raw[83:] = bytes([tail]) * 93
        else:
            raw[7:75] = block
            raw[75] = tail
        epoch, subsec = struct.unpack_from("<IH", raw, 7)
        self.db.execute("INSERT INTO revision_evidence VALUES (?,?,?,?,?,?)",
                        (source, rev, epoch, subsec, self.seq, bytes(raw)))
        if conflict:
            self.db.execute("INSERT INTO revision_evidence_conflict VALUES (?,?,?,?,?,?)",
                            (source, rev, 47, epoch, subsec, self.seq))

    def summary(self):
        return summarize_pip_ring_parity(self.db, "A")["outcomes"]

    def test_exact_copy_ignores_outer_time_and_unwritten_tail(self):
        self.add(22, 1000, tail=255, processing=0)
        self.add(22, 1000, tail=12, processing=0)
        self.add(26, 1000, tail=99, processing=0)
        self.assertEqual(self.summary()["exact_68_byte_match"],
                         {"prefixes": 1, "r22_rows": 2, "r26_rows": 1})

    def test_mismatches_and_ambiguous_prefixes(self):
        self.add(22, 1000, processing=0)
        self.add(26, 1000, processing=1)
        self.add(22, 1001, delta=1)
        self.add(26, 1001, delta=2)
        self.add(22, 1002)
        self.add(26, 1002)
        self.add(26, 1002, delta=1)
        report = self.summary()
        for category in ("processing_byte_only_mismatch", "other_payload_mismatch", "ambiguous_prefix"):
            self.assertEqual(report[category]["prefixes"], 1)
        self.assertEqual(report["exact_68_byte_match"]["prefixes"], 0)

    def test_conflict_source_and_one_sided_coverage(self):
        self.add(22, 1000, conflict=True)
        self.add(26, 1000)
        self.add(22, 1001)
        self.add(26, 1001, source="B")
        self.add(26, 1002)
        self.add(22, 1002, subversion=1)
        report = self.summary()
        for category in ("recorded_conflict", "r22_only", "r26_only"):
            self.assertEqual(report[category]["prefixes"], 1)
        self.assertEqual(report["exact_68_byte_match"]["prefixes"], 0)

    def test_empty_or_invalid_prefix_does_not_prove_equivalence(self):
        self.add(22, 0)
        self.add(26, 0)
        self.add(22, 1000, frac=32768)
        self.add(26, 1000, frac=32768)
        self.assertTrue(all(x["prefixes"] == 0 for x in self.summary().values()))
        report = summarize_pip_ring_parity(self.db, "A")
        self.assertFalse(report["capture_firmware_equivalence_verified"])
        self.assertFalse(report["physical_record_identity_verified"])
        with self.assertRaises(ValueError):
            summarize_pip_ring_parity(self.db, "")


if __name__ == "__main__":
    unittest.main()
