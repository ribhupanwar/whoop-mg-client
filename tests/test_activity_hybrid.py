import math
import unittest
from whoop.accuracy.activity_hybrid import combine, evaluate, fit, select_weight


def row(s,y,a,b): return s,y,(a,)*16,(b,)*16


class HybridTests(unittest.TestCase):
    def test_feature_shape_and_nonfinite(self):
        self.assertEqual(combine([1]*16,[2]*16),(1,)*16+(2,)*16)
        self.assertIsNone(combine([1]*15,[2]*16))
        self.assertIsNone(combine([math.nan]*16,[2]*16))

    def test_paired_exemplars_not_independent_minima(self):
        tr = [row(1,'a',0,4),row(1,'a',4,0),row(1,'b',1,1)]
        self.assertEqual(fit(tr,.5)(row(2,'b',0,0))[0][0],'b')

    def test_training_only_weight_selection(self):
        tr = [row(s,y,0,b) for s in (1,2,3) for y,b in [('a',0),('b',3)]]
        weight,scores = select_weight(tr)
        self.assertEqual(weight,.5)
        self.assertEqual(scores[0.],.5)
        self.assertEqual(scores[weight],1.)
        with self.assertRaises(ValueError): select_weight(tr[:4])

    def test_calibration_and_ties(self):
        tr = [row(1,'a',0,0),row(1,'b',4,4)]
        cal = [row(2,y,x,x) for y,x in [('a',0),('b',4)] for _ in range(3)]
        test = [row(3,'a',0,0),row(3,'b',4,4),row(3,'unknown_jump',2,2)]
        out = evaluate(tr,cal,test,.5)
        self.assertEqual((out['known'],out['correct'],out['unknown_rejected']),(2,2,1))
        with self.assertRaises(ValueError): evaluate(tr,cal,cal,.5)
        with self.assertRaises(ValueError): evaluate(tr,cal,[row(3,'c',0,0)],.5)

    def test_insufficient_calibration_abstains(self):
        tr = [row(1,'a',0,0),row(1,'b',4,4)]
        out = evaluate(tr,[row(2,'a',0,0)],[row(3,'a',0,0)],.5)
        self.assertEqual(out['accepted'],0)
