import math
import struct
import unittest
from dataclasses import replace

from whoop.accuracy.activity_hybrid import qualified_r21_features
from whoop.accuracy.activity_sensor_fusion_v27 import (
    TICK, Summary, spectral_features, motion_features, summary_context,
    capture_report,
)
from tests.test_activity_mg_capture import imu, records


class SensorFusionTests(unittest.TestCase):
    def test_spectral_frequency_and_constant_signal(self):
        x=[math.sin(2*math.pi*2*i/100) for i in range(1000)]
        zero=[0.]*1000
        v=spectral_features([x,zero,zero,zero,zero,zero])
        self.assertEqual(len(v),16)
        self.assertAlmostEqual(v[5],2.)
        self.assertGreater(v[2],.99)
        self.assertEqual(v[8:],(0.,)*8)
        self.assertIsNone(spectral_features([x]*5))
        self.assertIsNone(spectral_features([x]*5+[[float("nan")]*1000]))

    def test_spectral_rotation_invariance(self):
        x=[math.sin(2*math.pi*i/100) for i in range(1000)]
        z=[0.]*1000
        a=spectral_features([x,z,z,x,z,z])
        b=spectral_features([[v/math.sqrt(2) for v in x],
                             [v/math.sqrt(2) for v in x],z,z,x,z])
        for p,q in zip(a,b):
            self.assertAlmostEqual(p,q,places=8)

    def test_legacy_descriptor_exact_prefix(self):
        blocks=[imu(i) for i in range(10)]
        original=qualified_r21_features(blocks)
        fused=motion_features(blocks)
        self.assertEqual(fused[:32],original)
        self.assertEqual(len(fused),48)
        self.assertIsNone(motion_features(blocks[:9]))
        self.assertIsNone(motion_features(blocks[:5]+[imu(5,rail=True)]+blocks[6:]))

    def summaries(self,start=1000*TICK+123):
        return [Summary("a","c",start+i*TICK,start+(i+1)*TICK,
                        True,True,100+i,0 if i<5 else 1) for i in range(10)]

    def test_full_exact_context(self):
        rows=self.summaries()
        c=summary_context(rows[0].tick,"a","c",rows)
        self.assertEqual(c["matched"],10)
        self.assertEqual(c["hr_features"][0],104.5)
        self.assertEqual(c["gait_features"],(.5,0.,.5,0.,0.))

    def test_foreign_late_conflicting_or_missing_context(self):
        rows=self.summaries()
        t=rows[0].tick
        for r in (replace(rows[0],source="b"),replace(rows[0],clock="d"),
                  replace(rows[0],available_tick=t+11*TICK),
                  replace(rows[0],source_qualified=False),
                  replace(rows[0],tick=t+1)):
            c=summary_context(t,"a","c",[r]+rows[1:])
            self.assertEqual(c["matched"],9)
            self.assertIsNone(c["hr_features"])
            self.assertIsNone(c["gait_features"])
        c=summary_context(t,"a","c",rows+[replace(rows[0],hr=120)])
        self.assertEqual(c["conflicts"],1)
        self.assertIsNone(c["hr_features"])
        self.assertEqual(summary_context(t,"a","c",rows+[rows[0]])["matched"],10)

    def test_missing_hr_does_not_become_zero_or_remove_gait(self):
        rows=self.summaries()
        c=summary_context(rows[0].tick,"a","c",
                          [replace(rows[0],hr_qualified=False)]+rows[1:])
        self.assertEqual(c["qualified_hr"],9)
        self.assertIsNone(c["hr_features"])
        self.assertIsNotNone(c["gait_features"])

    def test_raw_crc_to_joint_context_without_persistence(self):
        rows=sum((records(imu(i)) for i in range(10)),[])
        r=capture_report(rows,"a","c",self.summaries())
        self.assertEqual(r["motion_qualified"],1)
        self.assertEqual(r["full_joint_context_windows"],1)
        self.assertEqual(r["workouts_persisted"],0)
        self.assertEqual(capture_report(rows)["full_joint_context_windows"],0)
        rows[1]["chunk"]=rows[1]["chunk"][:-2]+("00" if rows[1]["chunk"][-2:]!="00" else "ff")
        with self.assertRaises(ValueError):
            capture_report(rows)


if __name__=="__main__":
    unittest.main()
