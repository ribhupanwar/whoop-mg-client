import json
import unittest
from pathlib import Path


class V33CoverageHeartKeyFixtureTests(unittest.TestCase):
    def test_v33_invariants(self):
        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "v33_coverage_heartkey_fixtures.json"
        data = json.loads(path.read_text(encoding="utf-8"))

        self.assertFalse(data["binary_equivalence_assumed"])
        self.assertFalse(data["proprietary_weights_exported"])
        self.assertFalse(data["personal_data_exported"])

        # Complete 345-fn SIGPROC classification sums exactly to 345 / 126,512 B.
        sig = data["sigproc_345_classification"]
        self.assertEqual(sum(v["count"] for v in sig["tiers"].values()), sig["total_count"])
        self.assertEqual(sum(v["bytes"] for v in sig["tiers"].values()), sig["total_bytes"])
        self.assertEqual(sig["total_count"], 345)
        self.assertEqual(sig["total_bytes"], 126512)
        # Do not inflate semantic understanding to 100%.
        self.assertLess(sig["tiers"]["SEMANTIC_DOC_OR_TRIAGED"]["count"], sig["total_count"])

        # R17 HeartKey proof invariants (N-1 offset/sentinel & N-3 hardcoded 0x00).
        hk = data["r17_heartkey_status_proof"]
        self.assertEqual(hk["inner_21_22_unavailable_sentinel"], "0xFFFF")
        self.assertEqual(hk["inner_21_22_endian"], "little")
        self.assertFalse(hk["inner_21_22_units_verified"])
        self.assertTrue(hk["inner_23_hardcoded_zero"])
        self.assertEqual(hk["inner_23_other_writes_in_ecg_ao"], 0)
        self.assertEqual(hk["heartkey_external_callers"], 26)

        # 1,519 unreachable triage sums exactly.
        un = data["unreachable_1519_triage"]
        self.assertEqual(sum(v["count"] for v in un["categories"].values()), un["total_count"])
        self.assertEqual(un["total_count"], 1519)


if __name__ == "__main__":
    unittest.main()
