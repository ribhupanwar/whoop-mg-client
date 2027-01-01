import json
import unittest
from pathlib import Path


class V29SigprocLedgerFixtureTests(unittest.TestCase):
    def test_v29_invariants(self):
        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "v29_sigproc_345_ledger_fixtures.json"
        data = json.loads(path.read_text(encoding="utf-8"))
        self.assertFalse(data["binary_equivalence_assumed"])

        fs = data["family_summary"]
        self.assertEqual(sum(v["total"] for v in fs.values()), 345)
        self.assertEqual(sum(v.get("DOCUMENTED_OR_TRIAGED", 0) for v in fs.values()), data["documented_count"])
        self.assertEqual(sum(v["bytes"] for v in fs.values()), data["total_bytes"])
        self.assertGreater(data["documented_byte_pct"], 80.0)
        self.assertEqual(fs["TAG_READER_DIAGNOSTICS"].get("DOCUMENTED_OR_TRIAGED", 0), 0)

        # nonrep==0 is 100.0% 30-second overnight SpO2 burst windows (399 x 30s = 11,970s).
        nr0 = data["nonrep0_spo2_burst_proof"]
        self.assertEqual(nr0["n_seconds"], 11970)
        self.assertEqual(nr0["runs_count"], 399)
        self.assertEqual(nr0["runs_median_s"], 30.0)
        self.assertEqual(nr0["runs_max_s"], 30)
        self.assertEqual(sum(nr0["spo2_kind_dist"].values()), nr0["n_seconds"])
        self.assertGreater(nr0["sleep_state_dist"]["2"] / nr0["n_seconds"], 0.999)


if __name__ == "__main__":
    unittest.main()
