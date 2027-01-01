import math
import unittest
from tools.benchmark_activity_recofit import describe, evaluate, rep_count


class RecoFitTests(unittest.TestCase):
    def test_descriptor_shape(self):
        cols, v = describe([(1,2,3,4,5,6)]*250)
        self.assertEqual(len(v),36)
        self.assertEqual(v[:6],[1,0,0,0,0,0])
        self.assertEqual(len(cols[0]),50)

    def test_rep_cycles_and_flat_signal(self):
        a=[math.sin(2*math.pi*i/20) for i in range(210)]
        self.assertEqual(rep_count([a]*6,0,1),9)
        self.assertEqual(rep_count([[0]*100]*6,0,1),0)

    def test_split_and_abstention(self):
        def rows(s):
            out=[]
            for y,v in [('a',1.),('b',3.)]:
                cols,features=describe([(v,)*6]*250)
                out.extend(dict(label=y,subject=s,reps=5,cols=cols,v=features) for _ in range(3))
            return out
        train,cal,test=map(rows,(1,2,3))
        out=evaluate(train,cal,test)
        self.assertEqual((out['forced_correct'],out['accepted_correct']),(6,6))
        self.assertEqual(evaluate(train,cal[:1],test)['accepted'],0)
        with self.assertRaises(ValueError): evaluate(train,cal,cal)
