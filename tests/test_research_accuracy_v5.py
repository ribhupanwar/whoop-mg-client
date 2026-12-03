import math
import unittest
from whoop.research_accuracy_v5 import (
    Beat, rr_quality, irregular_rsa_window, nightly_irregular_rsa, paired_errors,
    reconstruct_v18_beats,
)


def breathing(seconds=60, rpm=15, start=0):
    t = float(start)
    out = []
    while t < start+seconds:
        rr = 800 + 50*math.sin(2*math.pi*rpm/60*t)
        t += rr/1000
        if t < start+seconds:
            out.append(Beat(t,rr))
    return out


class TestAccuracyV5(unittest.TestCase):
    def test_irregular_breathing(self):
        for rpm in (12, 15, 20):
            result = irregular_rsa_window(breathing(rpm=rpm),0)
            self.assertIsNotNone(result.rpm,result.reason)
            self.assertAlmostEqual(result.rpm,rpm,delta=0.6)

    def test_no_signal_and_discontinuous_window(self):
        flat = [Beat(i+1,1000) for i in range(59)]
        self.assertIsNone(irregular_rsa_window(flat,0).rpm)
        rows = breathing()
        self.assertIsNone(irregular_rsa_window(rows[:30]+rows[40:],0).rpm)
        self.assertIsNone(irregular_rsa_window(rows[:20]+[rows[19]]+rows[20:],0).rpm)

    def test_adaptive_flags_do_not_bridge_rejected_beat(self):
        rows = [Beat(i+1,1000) for i in range(60)]
        rows[25] = Beat(26,1900)
        result = rr_quality(rows)
        self.assertEqual(result.flags[25],"possible_missed_beat")
        self.assertEqual(result.clean_pairs,57)
        self.assertEqual(result.rmssd_ms,0)

    def test_nightly_coverage_and_provenance(self):
        rows = breathing(seconds=600)
        full = nightly_irregular_rsa(rows,0,600,time_source="observed_beat_time")
        self.assertEqual(full.attempts,10)
        self.assertAlmostEqual(full.rpm,15,delta=0.6)
        sparse = nightly_irregular_rsa(rows,0,1800,time_source="observed_beat_time")
        self.assertIsNone(sparse.rpm)
        self.assertEqual(sparse.attempts,30)
        with self.assertRaises(ValueError):
            nightly_irregular_rsa(rows,0,600,time_source="unknown")

    def test_reconstruction_rejects_clock_drift(self):
        from whoop.records import RecordHeader,V18Sample
        def rows(rr):
            return [V18Sample(header=RecordHeader(18,128,i,i,0),heart_rate=60,
                              rr_intervals_ms=[rr],dynamic_accel_g=0.01) for i in range(60)]
        self.assertEqual(len(reconstruct_v18_beats(rows(1000))),60)
        self.assertEqual(reconstruct_v18_beats(rows(500)),[])

    def test_common_nights_and_coverage(self):
        result = paired_errors({"a":15,"b":16,"c":17},{"a":16,"b":18},{"a":15.5,"c":17})
        self.assertEqual(result.common_nights,1)
        self.assertEqual(result.baseline_mae,1)
        self.assertEqual(result.candidate_mae,0.5)
        self.assertAlmostEqual(result.candidate_coverage,2/3)
        self.assertIsNone(paired_errors({"a":1},{},{"a":1}).candidate_mae)


if __name__ == "__main__":
    unittest.main()
