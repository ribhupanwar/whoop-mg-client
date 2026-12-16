import math
import unittest
from tools.benchmark_activity_directional import describe, dsads_segment, evaluate, mhealth_windows


class BenchmarkTests(unittest.TestCase):
    def test_resample_and_right_arm(self):
        line=','.join(str(i) for i in range(45))
        segment=dsads_segment([line]*125)
        self.assertEqual(segment[0],(9.,10.,11.,12.,13.,14.))
        a,b=describe(segment+segment,25)
        self.assertAlmostEqual(a[0],math.log1p(math.sqrt(9**2+10**2+11**2)))
        self.assertAlmostEqual(a[0],b[0])
        with self.assertRaises(ValueError): dsads_segment([line]*124)
        with self.assertRaises(ValueError): dsads_segment(['0,1']*125)

    def test_mhealth_label_and_invalid_boundary(self):
        p=['1']*24
        p[23]='7'; a=' '.join(p)
        p[23]='9'; b=' '.join(p)
        rows=[a]*499+[b]*500+[a]*500
        self.assertEqual([y for y,_,_ in mhealth_windows(rows)],['cycling','arm_raise'])

    def test_disjoint_evaluation(self):
        def row(s,y,x): return s,y,(x,)*16,(x,)*16
        train=[row(1,'cycling',0),row(1,'elliptical',2)]
        cal=[row(2,y,x) for y,x in [('cycling',0),('elliptical',2)] for _ in range(3)]
        test=[row(3,'cycling',0),row(3,'elliptical',2),row(3,'unknown_jump',1)]
        out=evaluate(train,cal,test,3)
        self.assertEqual((out['known'],out['correct'],out['unknown_rejected']),(2,2,1))
        with self.assertRaises(ValueError): evaluate(train,cal,cal,2)
