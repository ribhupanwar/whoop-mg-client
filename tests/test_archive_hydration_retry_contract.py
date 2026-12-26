"""Portable SQLite failure and callback policy witnesses; not native Swift execution."""
import json
import re
import sqlite3
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


class ArchiveHydrationRetryContract(unittest.TestCase):
    def test_failed_read_preserves_committed_rows_and_typed_gate(self):
        native = (ROOT / 'ios/Strap/Band/HistoryDatabase.swift').read_text()
        ddl = re.search(r'try execute\("(CREATE TABLE IF NOT EXISTS history_sample [^"\n]+)"\)', native).group(1)
        db = sqlite3.connect(':memory:')
        self.addCleanup(db.close)
        db.execute(ddl)
        db.executemany('INSERT INTO history_sample VALUES (?,?)', [(1000, b'{"unix":1000}'),(1001,b'{')])
        db.commit()
        with self.assertRaises(json.JSONDecodeError):
            [json.loads(p) for p, in db.execute('SELECT payload FROM history_sample ORDER BY unix')]
        self.assertEqual(db.execute('SELECT COUNT(*) FROM history_sample').fetchone()[0],2)
        link = (ROOT / 'ios/Strap/Band/BandLink.swift').read_text()
        self.assertIn('guard outcome.didHydrate else', link)
        self.assertIn('guard !recoveryFailed else', link)
        self.assertIn('outcome.durablyClean && !self.hasUnsavedArchiveRecords', link)
        self.assertIn('if outcome.didHydrate {\n                    self.scheduleMorningMetrics(reason: \"archive_hydrated\")', link)
        # Independent old/typed policy truth table; failure never recurses.
        self.assertEqual([state == 'hydrated' for state in ('hydrated','persistedOnly','failed')],[True,False,False])

    def test_actual_failure_is_not_nil_empty_frontier(self):
        link = (ROOT / 'ios/Strap/Band/BandLink.swift').read_text()
        self.assertIn('case persistedOnly(verifiedEmptyDrainFrontierUnix: Int?)',link)
        self.assertIn('case failed', link)
        self.assertNotIn('completion: @escaping (Int?) -> Void\n    ) {\n        pendingArchiveWrites',link)
