import unittest
try:
    import numpy as np
    from tools.research_activity_recofit_continuous_v330 import align, choose, annotations, TARGETS
except ModuleNotFoundError as exc:
    if exc.name not in {"numpy", "scipy"}:
        raise
    np = None

@unittest.skipIf(np is None, "scientific dependencies installed by focused original-replay CI")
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

    def test_annotation_conflicts_are_not_negative_truth(self):
        rec=np.empty(1,dtype=[("activityStartMatrix","O")])
        rec[0]["activityStartMatrix"]=np.array([
            ["non-exercise",0.,10.,"",0],
            ["Chest Press (rack)",2.,8.,"",5],
            ["non-exercise",10.,10.,"",0]],dtype=object)
        self.assertEqual(annotations(rec[0]),[{"label":"Chest Press (rack)","start":2.,"end":8.,"reps":5}])
        rec[0]["activityStartMatrix"]=np.array([["Chest Press (rack)",2.,8.,"",5],["Lateral Raise",4.,9.,"",5]],dtype=object)
        with self.assertRaisesRegex(ValueError,"overlapping_targets"): annotations(rec[0])

    def test_seven_column_original_source_schema(self):
        rec=np.empty(1,dtype=[("activityStartMatrix","O")])
        rec[0]["activityStartMatrix"]=np.array([
            ["Chest Press (rack)",2.,8.,"",5,"unknown-metadata",999],
            ["Lateral Raise",10.,20.,"",7,"unknown-metadata",1000]],dtype=object)
        self.assertEqual(annotations(rec[0]),[
            {"label":"Chest Press (rack)","start":2.,"end":8.,"reps":5},
            {"label":"Lateral Raise","start":10.,"end":20.,"reps":7}])
        rec[0]["activityStartMatrix"]=np.empty((2,6),dtype=object)
        with self.assertRaisesRegex(ValueError,"annotation_schema"): annotations(rec[0])
