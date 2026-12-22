import json
import unittest

from tools.replay_sleep_wake_shadow import inputs, observation


def case(s, partition):
    return {"a":s,"z":s+2400,"s":s+60,"e":s+2460,"partition":partition,
            "ref":dict(tib=40,total_sleep=38,awake=2,light=19,deep=10,rem=9)}


def packet(unix=100, rr=True):
    return json.dumps(dict(
        header=dict(version=18,flags=128,recordIndex=424,unix=unix,subsecQ15=1873),
        heartRate=62,heartRateAlt=64,rrIntervalsMS=[976] if rr else [],
        rrPaddingValid=rr,dynamicAccelG=.007,gravityXG=.1,gravityYG=None,gravityZG=.67,
        skinTempC=None,sleepState=2,sleepStateByte=32,cardiacFlags=17,
        hrQualityFlags=3,signalQualityLogVariance=.23))


class ReplayContractTests(unittest.TestCase):
    def test_exact_archive_identity_and_nullable_fields_are_preserved(self):
        sample,row=observation(100,packet())
        self.assertEqual((sample.header.unix,sample.header.subsec_q15,sample.header.flags),
                         (100,1873,128))
        self.assertEqual(sample.sleep_state_byte,32)
        self.assertEqual(sample.sleep_state,2)
        self.assertEqual(sample.hr_quality_flags,3)
        self.assertIsNone(sample.gravity_g)
        self.assertTrue(row.rr_present)
        self.assertFalse(observation(100,packet(rr=False))[1].rr_present)
        with self.assertRaisesRegex(ValueError,"header"):
            observation(101,packet())

    def test_divided_frozen_cohort_is_chronological_and_duplicate_free(self):
        both=[case(1000,"development"),case(10000,"heldout")]
        self.assertEqual(inputs(json.dumps(both)),both)
        for bad in [both[::-1], both+[case(30000,"development")], both+[both[1]],
                    [both[0]], [dict(both[0],s=100000),both[1]]]:
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                inputs(json.dumps(bad))


if __name__ == "__main__":
    unittest.main()
