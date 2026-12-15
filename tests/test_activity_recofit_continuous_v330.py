import unittest
import numpy as np
from tools.research_activity_recofit_continuous_v330 import align, choose, TARGETS

class ContinuousTests(unittest.TestCase):
    def test_pair_and_split(self):
        a=np.column_stack((np.arange(10)*.02,np.ones((10,3))))
        g=np.delete(a,5,axis=0)
        runs,n=align(a,g)
        self.assertEqual(n,{"accel":10,"gyro":9,"paired":9})
        self.assertEqual([len(r["rows"]) for r in runs],[5,4])
    def test_nonfinite_axis_and_clock(self):
        a=np.column_stack((np.arange(10)*.02,np.ones((10,3))))
        g=a.copy();g[3,2]=np.nan
        self.assertEqual(align(a,g)[1]["paired"],9)
        a[1,0]=a[0,0]
        with self.assertRaises(ValueError):align(a,g)
    def test_no_reused_gyro_sample(self):
        a=np.column_stack(([0.,.004,.02],np.ones((3,3))))
        g=np.column_stack(([.002,.02],np.ones((2,3))))
        self.assertEqual(align(a,g)[1]["paired"],1)
    def test_metadata_only_disjoint(self):
        v=[{"annotations":[{"label":next(iter(TARGETS))}]}]
        self.assertEqual(choose([(1,"old",v),(2,"old",v),(3,"new",v)],{1:"old"}),[(3,v)])
