import unittest
from tools.benchmark_stress_reference import reference_bins, compare, report_candidates


class StressReferenceTests(unittest.TestCase):
    def test_projected_resolution_and_offset(self):
        b=reference_bins({"timeline":{"start":"2026-11-30T00:00:00+05:30","step_min":30,"levels":[1.2,None,2.0]}})
        self.assertEqual(len(b),2)
        self.assertEqual(b[0]["end_unix"]-b[0]["start_unix"],1800)
        self.assertEqual(b[1]["start_unix"]-b[0]["start_unix"],3600)
        with self.assertRaises(ValueError):
            reference_bins({"timeline":{"start":"2026-11-30T00:00:00","step_min":30,"levels":[1]}})
        with self.assertRaises(ValueError):
            reference_bins({"timeline":{"start":"2026-11-30T00:00:00Z","step_min":1,"levels":[1]}})

    def test_no_interpolation_or_unmatched_comparison(self):
        b=reference_bins([{"start_unix":0,"end_unix":1800,"score":1}])
        c={i*60:{"v3":1.2,"atria_v4_adapter":1.1} for i in range(24)}
        rows,m=compare(c,b)
        self.assertEqual(len(rows),1)
        self.assertAlmostEqual(m["v3"]["mae"],.2)
        self.assertAlmostEqual(m["atria_v4_adapter"]["mae"],.1)
        self.assertEqual(compare({},b)[1]["matched_bins"],0)
        self.assertIsNone(compare({},b)[1]["v3"])

    def test_common_evidence_and_causal_gate(self):
        ref={"days":14,"endUnix":0,"hr":[55,65,75]*6,"lnRMSSD":[3,4,5]*6}
        point={"unix":60,"hr":70,"rmssd":30,"motionG":.01,"index":1.2,"source":"Historical V18"}
        r=report_candidates({"reference":ref,"points":[point]},55,180)
        self.assertTrue(0<=r[60]["atria_v4_adapter"]<=3)
        with self.assertRaises(ValueError):
            report_candidates({"reference":ref,"points":[dict(point,unix=0)]},55,180)
        with self.assertRaises(ValueError):
            report_candidates({"reference":ref,"points":[point,point]},55,180)


if __name__ == "__main__":
    unittest.main()
