import sqlite3
import unittest

from tools.research.verify_android_54830_rev2_upload import (
    TABLES, schema, synthetic_duplicate_probe,
)


class Rev2UploadContractTests(unittest.TestCase):
    def test_distinct_payloads_with_same_key_are_ignored(self):
        for table in TABLES:
            with self.subTest(table=table):
                self.assertEqual(synthetic_duplicate_probe(table), [('first', b'one')])

    def test_distinct_sequence_numbers_and_id_order(self):
        with sqlite3.connect(':memory:') as db:
            for statement in schema(TABLES[0]):
                db.execute(statement)
            db.executemany(
                'INSERT OR IGNORE INTO table_rev2_raw_data '
                '(packet_time_stamp, sequence_no, metadata, received_packet_raw) VALUES (?, ?, ?, ?)',
                [(200, 1, 'a', b'a'), (100, 1, 'a', b'b'), (200, 2, 'a', b'c')],
            )
            self.assertEqual(db.execute(
                'SELECT received_packet_raw FROM table_rev2_raw_data ORDER BY id ASC'
            ).fetchall(), [(b'a',), (b'b',), (b'c',)])
            db.execute('DELETE FROM table_rev2_raw_data WHERE id = ?', (2,))
            self.assertEqual(db.execute(
                'SELECT received_packet_raw FROM table_rev2_raw_data ORDER BY id ASC'
            ).fetchall(), [(b'a',), (b'c',)])

    def test_reject_unknown_table(self):
        with self.assertRaises(ValueError):
            schema('not_a_rev2_table')
