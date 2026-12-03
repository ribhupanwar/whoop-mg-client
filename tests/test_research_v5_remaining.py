import math
import unittest
from dataclasses import replace
from whoop.research_v5_remaining import (
    RateEvidence, MotionPoint, MetricObservation, fuse_rate_window, nightly_fusion,
    harnet10_input, sleep_subject_holdout, heldout_release_evidence,
)


class TestRemainingV5(unittest.TestCase):
    def rate(self,source,rpm=15,start=0):
        return RateEvidence(start,start+60,source,rpm,0.9,True,True)

    def test_fusion_requires_exact_interval_and_agreement(self):
        rr=self.rate("rr")
        self.assertIsNone(fuse_rate_window(0,60,[rr,self.rate("optical",start=1)]).rpm)
        self.assertIsNone(fuse_rate_window(0,60,[rr,self.rate("imu",18)]).rpm)
        self.assertIsNone(fuse_rate_window(0,60,[rr,replace(self.rate("imu"),clock_verified=False)]).rpm)
        r=fuse_rate_window(0,60,[rr,self.rate("optical",16),self.rate("imu",15.5)])
        self.assertEqual(r.rpm,15.5)
        self.assertEqual(len(r.sources),3)
        self.assertIsNone(fuse_rate_window(0,60,[rr,self.rate("rr",16),self.rate("imu")]).rpm)

    def test_fusion_missing_and_duplicate_schedule(self):
        windows=[fuse_rate_window(i,i+60,[self.rate("rr",start=i),self.rate("imu",start=i)])
                 for i in (0,60,120)]
        expected=[(i,i+60) for i in (0,60,120,180)]
        self.assertEqual(nightly_fusion(windows,expected)["rpm"],15)
        self.assertIsNone(nightly_fusion(windows,expected+[(240,300),(300,360)])["rpm"])
        with self.assertRaises(ValueError):
            nightly_fusion(windows,expected+[(0,60)])

    def points(self, signal=lambda t: (1.,2.,3.)):
        return [MotionPoint(-0.2+i/100,signal(-0.2+i/100),True) for i in range(1040)]

    def test_harnet_shape_and_axis_permutation(self):
        out=harnet10_input(self.points(),0,axis_map=(2,-1,3),calibration_verified=True,clock_verified=True)
        self.assertEqual(tuple(map(len,out)),(300,300,300))
        self.assertAlmostEqual(out[0][0],2)
        self.assertAlmostEqual(out[1][-1],-1)

    def test_harnet_rejects_gap_and_offwrist(self):
        pts=self.points()
        pts[100]=replace(pts[100],wearing=False)
        opts=dict(axis_map=(1,2,3),calibration_verified=True,clock_verified=True)
        self.assertIsNone(harnet10_input(pts,0,**opts))
        self.assertIsNone(harnet10_input(self.points()[:-1],0,**opts))
        self.assertIsNone(harnet10_input(self.points(),0,**{**opts,"calibration_verified":False}))

    def test_harnet_filter_attenuates_high_frequency(self):
        pts=self.points(lambda t:(math.sin(2*math.pi*35*t),0.,1.))
        out=harnet10_input(pts,0,axis_map=(1,2,3),calibration_verified=True,clock_verified=True)
        self.assertLess(max(abs(v) for v in out[0]),0.1)

    def test_sleep_subject_split_allows_overlapping_clock(self):
        rows=[]
        stages=("awake","light","deep","rem")
        for subj in ("a","b","c"):
            for night in range(2):
                for j,stage in enumerate(stages):
                    rows.append(dict(subject=subj,night=str(night),epoch_unix=night*3600+j*30,
                                     reference_stage=stage,baseline_stage="light",hr=60+j*5))
        report=sleep_subject_holdout(rows,"c",iterations=2)
        self.assertEqual(report["training_subjects"],2)
        self.assertEqual(report["report"]["test_nights"],2)
        with self.assertRaises(ValueError):
            sleep_subject_holdout(rows,"missing")

    def test_holdout_gate_does_not_promote(self):
        rows=[MetricObservation(i,50,54,51) for i in range(12)]
        opts=dict(trained_through=3,minimum_common=5,minimum_coverage=0.8,min_mae_gain=0.1)
        r=heldout_release_evidence(rows,**opts)
        self.assertEqual(r["common_count"],8)
        self.assertEqual(r["candidate_mae"],1)
        self.assertTrue(r["numeric_gate_pass"])
        self.assertFalse(r["production_promotion_authorized"])
        rows[-1]=replace(rows[-1],candidate=None)
        self.assertFalse(heldout_release_evidence(rows,**opts)["numeric_gate_pass"])
        with self.assertRaises(ValueError):
            heldout_release_evidence(rows+[rows[0]],**opts)


if __name__ == "__main__":
    unittest.main()
