import unittest

from whoop.accuracy.activity_repetitions_adaptive import AdaptiveRepetitionReference
from tools.benchmark_activity_strength_adaptive import adaptive_count


class AdaptiveStrengthTests(unittest.TestCase):
    def new(self):
        return AdaptiveRepetitionReference(low=-.5, high=.5, minimum=6,
                                           maximum=100, lookback=20)

    def events(self, values):
        c = self.new()
        return [e for i,v in enumerate(values) if (e := c.consume(i,v)) is not None]

    def test_prefix_invariance_and_complete_cycles(self):
        a = [-1,0,0,1,0,0,-1,0,0,1,0,0,-1,0,1]
        self.assertEqual(len(self.events(a)),2)
        extended = self.events(a+[99,-99]*40)
        self.assertEqual(self.events(a),[e for e in extended if e.end<len(a)])
        self.assertEqual(self.events(a[:6]),[])

    def test_gap_and_invalid_reset_history(self):
        c = self.new()
        for i,v in enumerate([-1]*20+[1]):
            c.consume(i,v)
        self.assertEqual(len(c.history),20)
        self.assertIsNone(c.consume(22,-1))
        self.assertEqual(len(c.history),1)
        self.assertIsNone(c.consume(23,None))
        self.assertEqual(len(c.history),0)
        with self.assertRaises(ValueError):
            c.consume(23,0)

    def test_latched_thresholds_and_bounded_history(self):
        c = self.new()
        for i in range(20):
            c.consume(i,-1)
        c.consume(20,10)
        self.assertIsNotNone(c.peak)
        latched = c.latched_low,c.latched_high
        for i in range(21,40):
            c.consume(i,10)
        self.assertEqual((c.latched_low,c.latched_high),latched)
        self.assertEqual(len(c.history),20)

    def test_fixed_baseline(self):
        a = [-1,0,0,1,0,0,-1,0,0,1,0,0,-1]
        p = dict(axis=0,sign=1,low=-.5,high=.5)
        self.assertEqual(adaptive_count([a],p,0),2)
        self.assertEqual(adaptive_count([a],p,20),2)
