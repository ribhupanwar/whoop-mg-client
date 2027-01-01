import sqlite3
import struct
import unittest
from wad_r21_reconcile_v54 import Reconcile, identity, source_candidate


def body(seq, packet=43, variant=0, epoch=100):
    b = bytearray(1232)
    b[:2] = bytes((packet, 21))
    struct.pack_into('<IIH', b, 3, seq, epoch, 0)
    b[20] = variant
    return bytes(b)


class Tests(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(':memory:')
        self.addCleanup(self.db.close)
        self.db.executescript('''CREATE TABLE revision_evidence(source TEXT, revision INTEGER,epoch INTEGER,subsec INTEGER,sequence INTEGER,payload BLOB);
        CREATE TABLE revision_evidence_conflict(source TEXT, revision INTEGER,epoch INTEGER,subsec INTEGER,sequence INTEGER,conflicting_payload BLOB);
        CREATE TABLE capture_inventory(filename TEXT,source TEXT,source_confidence TEXT,file_size INTEGER);
        CREATE TABLE imu_second_summary(source TEXT,unix INTEGER);''')

    def put(self, data, source='a', conflict=False):
        name = 'revision_evidence_conflict' if conflict else 'revision_evidence'
        self.db.execute(f'INSERT INTO {name} VALUES (?,?,?,?,?,?)', (source,21,*identity(data),data))

    def test_duplicate_and_transport_neutral(self):
        self.put(body(1))
        r = Reconcile(self.db)
        r.observe(body(1),'a')
        r.observe(body(1),'a')
        r.observe(body(1,47),'a')
        x=r.report()
        self.assertEqual(x['raw']['distinct_full_bodies'],2)
        self.assertEqual(x['raw']['distinct_transport_neutral_bodies'],1)
        self.assertEqual(x['raw']['repeated_full_body_occurrences'],1)
        self.assertEqual(x['inventory_labeled_pair_disposition'],{'primary_exact':1,'primary_transport_neutral_only':1})
        self.assertEqual(x['database']['primary_rows_with_exact_wire_content'],1)
        self.assertEqual(x['database']['primary_rows_with_transport_neutral_wire_content_including_exact'],1)

    def test_conflicts_and_missing(self):
        self.put(body(1)); self.put(body(1,variant=1),conflict=True)
        self.db.execute("INSERT INTO imu_second_summary VALUES ('a',100)")
        r=Reconcile(self.db)
        for b in [body(1),body(1,variant=1),body(1,variant=2),body(2)]: r.observe(b,'a')
        x=r.report()
        self.assertEqual(x['inventory_labeled_pair_disposition'],{'primary_exact':1,'conflict_content_only':1,'same_header_different_content':1,'header_absent_for_labeled_source':1})
        self.assertEqual(x['matched_labeled_source_seconds_with_summary_row'],1)
        self.assertEqual(x['matched_labeled_source_seconds_with_recorded_conflict'],1)

    def test_source_union_and_unattributed(self):
        self.put(body(1),'a'); self.put(body(1,47),'b')
        r=Reconcile(self.db)
        r.observe(body(1,47),'a'); r.observe(body(1),'b'); r.observe(body(1),'c'); r.observe(body(1))
        x=r.report()
        self.assertEqual(x['inventory_labeled_pair_disposition'],{'primary_transport_neutral_only':2,'other_source_content_only':1,'unattributed_distinct_bodies':1})
        self.assertEqual(x['distinct_wire_bodies_matching_multiple_storage_sources'],2)
        self.assertEqual(x['raw']['distinct_full_bodies'],2)
        self.assertEqual(x['raw']['distinct_source_label_body_pairs'],4)

    def test_inventory_label_guards(self):
        self.assertEqual(source_candidate(('a','explicit_runtime',50),50,1),'a')
        self.assertEqual(source_candidate(('a','owner_confirmed_same_band',50),50,1),'a')
        for row,size,n in [(None,50,1),(('a','unattributed',50),50,1),(('a','explicit_runtime',49),50,1),(('a','explicit_runtime',50),50,2)]:
            self.assertIsNone(source_candidate(row,size,n))

    def test_storage_key_mismatch_fails(self):
        self.db.execute('INSERT INTO revision_evidence VALUES (?,?,?,?,?,?)',('a',21,999,0,1,body(1)))
        with self.assertRaisesRegex(ValueError,'identity mismatch'): Reconcile(self.db)

    def test_missing_conflict_schema_fails(self):
        self.db.execute('DROP TABLE revision_evidence_conflict')
        with self.assertRaisesRegex(ValueError,'required raw/conflict'): Reconcile(self.db)

    def test_readonly_and_empty_denominators(self):
        self.db.execute('DROP TABLE imu_second_summary')
        r=Reconcile(self.db)
        r.observe(b'bad')
        x=r.report()
        self.assertEqual(x['raw']['invalid_body_occurrences'],1)
        self.assertEqual(x['raw']['distinct_full_bodies'],0)
        self.assertEqual(x['database']['revision_evidence_rows'],0)
        self.assertIsNone(x['matched_labeled_source_seconds_with_summary_row'])
        with self.assertRaises(sqlite3.OperationalError): self.db.execute('DELETE FROM revision_evidence')

if __name__ == '__main__': unittest.main()
