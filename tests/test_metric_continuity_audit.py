import json
from pathlib import Path
import sqlite3
from tempfile import TemporaryDirectory
import unittest

from tools.audit_metric_continuity import admission, audit


class TestMetricAudit(unittest.TestCase):
    def test_prefilter_reasons(self):
        row = {"heartRate": 60, "rrIntervalsMS": [1000]}
        self.assertEqual(admission(row), "rr_candidate_unknown_motion")
        for extra, reason in [
            ({"heartRate": 0}, "invalid_hr"),
            ({"rrPaddingValid": False}, "bad_padding"),
            ({"dynamicAccelG": .11}, "motion_above_quiet"),
            ({"dynamicAccelG": 0, "skinTempC": 22}, "cold_still"),
            ({"rrIntervalsMS": [199, 3001]}, "no_in_range_rr"),
            ({"dynamicAccelG": .01}, "rr_candidate_quiet"),
        ]:
            self.assertEqual(admission({**row, **extra}), reason)

    def test_conservation_and_scope(self):
        with TemporaryDirectory() as directory:
            path = Path(directory) / "history.sqlite"
            db = sqlite3.connect(path)
            db.execute("CREATE TABLE history_sample (unix INTEGER PRIMARY KEY, payload BLOB)")
            db.execute("CREATE TABLE stress_minute (model_version INTEGER, unix INTEGER, payload BLOB)")
            row = {"header": {"unix": 100000}, "heartRate": 60, "rrIntervalsMS": [900]}
            db.executemany("INSERT INTO history_sample VALUES (?,?)",
                           [(100000, json.dumps(row)), (99999, json.dumps(row)), (99997, b"bad")])
            minute = {"unix": 99960, "method": "HRV", "confidence": "high", "index": 0, "estimated": False}
            db.executemany("INSERT INTO stress_minute VALUES (?,?,?)", [
                (1, 99960, b"old"), (2, 99960, json.dumps(minute)),
                (2, 99960, json.dumps({**minute, "method": "unavailable"})),
            ])
            db.commit()
            db.close()
            before = path.read_bytes()
            report = audit(path, 2)
            self.assertEqual(path.read_bytes(), before)
            self.assertEqual(report["absent_seconds"], 86397)
            self.assertEqual(report["rr_prefilter"],
                             {"key_mismatch": 1, "malformed": 1, "rr_candidate_unknown_motion": 1})
            self.assertEqual(report["persisted_stress"],
                             {"incompatible_model": 1, "candidate_all_scopes": 1, "unavailable": 1})
            self.assertIsNone(report["published"])
            Path(str(path) + "-wal").touch()
            with self.assertRaises(ValueError):
                audit(path, 2)
