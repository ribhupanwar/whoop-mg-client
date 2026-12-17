import unittest
try:
    import numpy as np
    from tools.research_activity_recofit_whole_sets import proposals,supervised_labels,durations,nms,geometry,FRAGMENT
except ModuleNotFoundError as exc:
    if exc.name not in {"numpy","scipy","sklearn"}:raise
    np=None

@unittest.skipIf(np is None,"scientific dependencies installed in focused CI")
class WholeSetTests(unittest.TestCase):
    def fixture(self):
        return {"starts":np.arange(17)*50,"times":np.arange(1000)*.02,
                "rows":np.ones((1000,6)),"x":np.ones((17,96))}
    def test_duration_bank_training_only(self):
        s={"split":"train","annotations":[{"label":"Squat","start":0,"end":d} for d in (8,12,20,35,50)]}
        self.assertTrue(all(6<=d<=80 for d in durations([s],["Squat"])))
        with self.assertRaisesRegex(ValueError,"split"):durations([{**s,"split":"test"}],["Squat"])
    def test_pooled_measured_intervals(self):
        r=self.fixture();p=proposals(r,[6,10])
        self.assertEqual(p["features"].shape[1],193)
        self.assertTrue(np.isfinite(p["features"]).all())
        self.assertTrue(np.allclose(p["features"][:,:96],1.))
        self.assertTrue(np.allclose(p["features"][:,96:192],0.))
        self.assertTrue(np.all(p["hi"]<=len(r["rows"])))
        self.assertTrue(np.allclose(p["end"]-p["begin"],(p["hi"]-p["lo"])*.02))
    def test_gap_not_bridged(self):
        r=self.fixture();r["starts"][5:]+=50
        with self.assertRaisesRegex(ValueError,"contiguous"):proposals(r,[6])
    def test_training_labels_and_hard_negatives(self):
        p={"begin":np.array([0.,0.,10.,20.,30.]),"end":np.array([10.,3.,20.,30.,40.])}
        ann=[{"label":"Squat","start":0.,"end":10.},{"label":"Non-Exercise","start":10.,"end":20.},
             {"label":"Walk","start":20.,"end":30.}]
        self.assertEqual(list(supervised_labels(p,ann,["Squat"])),["Squat",FRAGMENT,"@background","@other",None])
    def test_competing_proposals_nonoverlap(self):
        a={"start":1.,"end":10.,"label":"Squat","confidence":.8,"margin":.2}
        b={**a,"start":8.,"end":15.,"label":"Press","confidence":.7}
        c={**a,"start":10.,"end":18.,"confidence":.6}
        self.assertEqual([p["label"] for p in nms([b,c,a],.5,.1)],["Squat","Squat"])
    def test_geometry_not_a_prediction(self):
        s={"annotations":[{"label":"Squat","start":0.,"end":10.},{"label":"Squat","start":20.,"end":30.}]}
        q=geometry([(s,[],[(np.array([0.]),np.array([10.]))])],["Squat"])
        self.assertEqual(q["individuallyMatchableAtIoU50"],1)
        self.assertEqual(q["truthSets"],2)
        self.assertTrue(q["notOneToOneOrAccuracy"])
