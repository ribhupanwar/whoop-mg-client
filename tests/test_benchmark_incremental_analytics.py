import json
import sqlite3
import tempfile
import unittest
from pathlib import Path

from tools.benchmark_incremental_analytics import measure_sqlite_and_incremental


class BenchmarkIncrementalAnalyticsTests(unittest.TestCase):
    def test_synthetic_sqlite_benchmark_and_equivalence(self):
        with tempfile.TemporaryDirectory() as tmp:
            db_path = Path(tmp) / "test.sqlite"
            con = sqlite3.connect(str(db_path))
            con.execute("CREATE TABLE history_sample (unix INTEGER PRIMARY KEY, payload TEXT NOT NULL)")
            base = 1_796_000_000
            rows = [(base + s, json.dumps({"heartRate": 75 + (s % 40)})) for s in range(0, 172_800, 10)]
            con.executemany("INSERT INTO history_sample (unix, payload) VALUES (?, ?)", rows)
            con.commit()
            con.close()

            metrics = measure_sqlite_and_incremental(db_path)
            self.assertEqual(int(metrics["total_rows"]), len(rows))
            self.assertAlmostEqual(metrics["full_vs_split_diff"], 0.0, places=9)
            self.assertGreater(metrics["speedup_x"], 1.0)


if __name__ == "__main__":
    unittest.main()
