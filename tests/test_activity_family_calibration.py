import unittest
from whoop.accuracy.activity_family import BASIC_DOMAIN, MHEALTH_DOMAIN, R21_DOMAIN, fit
from whoop.accuracy.activity_family_calibration import ClassLimit, CalibratedFamilyModel, calibrate
from tools.benchmark_activity_mhealth import windows, evaluate


def vector(v):
    return (float(v),)*16


class CalibrationTests(unittest.TestCase):
    def setUp(self):
        self.model = fit([(vector(0),'rest'), (vector(2),'running')], MHEALTH_DOMAIN)

    def test_calibration_correct_winners_only_and_minimum(self):
        rows = [(vector(x),'rest') for x in (0, .1, .2)] + [(vector(2),'rest'), (vector(2),'running')]
        policy = calibrate(self.model, rows, MHEALTH_DOMAIN)
        self.assertEqual(policy.limits['rest'].n, 3)
        self.assertNotIn('running', policy.limits)
        self.assertEqual(policy.decide(vector(.1), MHEALTH_DOMAIN), 'rest')
        self.assertIsNone(policy.decide(vector(2), MHEALTH_DOMAIN))
        self.assertIsNone(policy.decide(vector(1), MHEALTH_DOMAIN))
        self.assertIsNone(policy.decide(vector(100), MHEALTH_DOMAIN))
        self.assertIsNone(policy.decide(vector(0), R21_DOMAIN))
        with self.assertRaises(ValueError):
            calibrate(self.model, rows, BASIC_DOMAIN)

    def test_invalid_policy_and_tie(self):
        for limit in (ClassLimit(2,1,0), ClassLimit(3,float('inf'),0), ClassLimit(3,1,-1)):
            self.assertIsNone(CalibratedFamilyModel(self.model, {'rest':limit}).decide(vector(0), MHEALTH_DOMAIN))
        p = CalibratedFamilyModel(self.model, {'rest':ClassLimit(3,10,0)})
        self.assertIsNone(p.decide(vector(1), MHEALTH_DOMAIN))

    def test_window_boundaries(self):
        def row(label):
            return ' '.join(['0']*14+['9.80665']+['0']*8+[str(label)])
        self.assertEqual(list(windows([row(1)]*250+[row(2)]*250)), [])
        self.assertEqual(list(windows([row(4)]*250+[row(0)]+[row(4)]*250)), [])
        got = list(windows([row(9)]*500+[row(12)]*500))
        self.assertEqual([y for _,y in got], ['cycling','unknown_jump'])
        self.assertEqual(len(got[0][0]),16)

    def test_subject_split_and_unknown(self):
        train = [(2,vector(0),'rest'),(3,vector(2),'running')]
        cal = [(4,vector(0),'rest')]*3+[(4,vector(2),'running')]*3
        test = [(5,vector(0),'rest'),(5,vector(100),'unknown_jump')]
        got = evaluate(train,cal,test)
        self.assertEqual((got['known_correct'],got['unknown_rejected']),(1,1))
        with self.assertRaises(ValueError):
            evaluate(train,cal,[(2,vector(0),'rest')])
