import json
import sqlite3
import tempfile
import unittest
from pathlib import Path

from tools.benchmark_incremental_analytics import measure_sqlite_and_incremental


def _make_v18_payload(unix: int, hr: int, accel: float, rr: list[int]) -> str:
    return json.dumps(
        {
            "header": {
                "version": 18,
                "flags": 128,
                "recordIndex": unix,
                "unix": unix,
                "subsecQ15": 0,
            },
            "heartRate": hr,
            "rrIntervalsMS": rr,
            "dynamicAccelG": accel,
            "sleepState": 2 if hr < 62 and accel < 0.02 else 0,
        }
    )


class BenchmarkIncrementalAnalyticsTests(unittest.TestCase):
    def test_synthetic_production_checkpoint_benchmark_and_equivalence(self):
        with tempfile.TemporaryDirectory() as tmp:
            db_path = Path(tmp) / "test.sqlite"
            con = sqlite3.connect(str(db_path))
            con.execute("CREATE TABLE history_sample (unix INTEGER PRIMARY KEY, payload TEXT NOT NULL)")
            # Align to 00:00 UTC across 3 days at 1 Hz (0..86400*3 in 30s steps -> fast test; wait: sleep/hrv need >=1Hz)
            base = 1_796_083_200  # 2026-11-30 00:00:00 UTC
            rows = []
            # Create 3 UTC days: overnight sleep 00:00-02:00 UTC (7200s) + awake hours 10:00-11:00 UTC
            for d in range(3):
                day_start = base + d * 86_400
                for s in range(0, 7200):
                    u = day_start + s
                    rows.append((u, _make_v18_payload(u, 52 + (s % 3), 0.008, [1100])))
                for s in range(36_000, 39_600):
                    u = day_start + s
                    rows.append((u, _make_v18_payload(u, 118 + (s % 10), 0.18, [])))
            con.executemany("INSERT INTO history_sample (unix, payload) VALUES (?, ?)", rows)
            con.commit()
            con.close()

            metrics = measure_sqlite_and_incremental(db_path)
            self.assertEqual(int(metrics["total_rows"]), len(rows))
            self.assertEqual(int(metrics["days_analyzed"]), 3)
            self.assertEqual(int(metrics["warm_cache_hits"]), 2)
            self.assertEqual(int(metrics["warm_recomputed_days"]), 1)
            self.assertAlmostEqual(metrics["full_vs_split_diff"], 0.0, places=9)
            self.assertGreater(metrics["speedup_x"], 1.0)


if __name__ == "__main__":
    unittest.main()
