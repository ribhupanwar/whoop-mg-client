import unittest
from tools.benchmark_activity_strength_causal import count, fit_policies


class StrengthCausalTests(unittest.TestCase):
    def test_counter_uses_frozen_threshold_and_keeps_only_completed_cycles(self):
        p = dict(axis=0, sign=1, low=-.5, high=.5)
        a = [-1,0,0,1,0,0,-1,0,0,1,0,0,-1,0,1]
        self.assertEqual(count([a], p), 2)
        self.assertEqual(count([a[:6]], p), 0)
        self.assertEqual(count([a[:7]], p), 1)

    def test_fitted_policy_uses_training_only(self):
        a = [-1,0,0,1,0,0,-1,0,0,1,0,0,-1]
        train = [dict(label='curl', cols=[a]*6, reps=2)]
        p = fit_policies(train)['curl']
        self.assertEqual(p['axis'], 0)
        self.assertEqual(p['sign'], 1)
        self.assertEqual(count(train[0]['cols'],p),2)

    def test_missing_motion_has_no_fitted_policy(self):
        with self.assertRaises(ValueError):
            fit_policies([dict(label='curl', cols=[[0]*20]*6, reps=5)])
