import unittest
try:
    import numpy as np
    from tools.research_activity_recofit_seeded_v342 import seed_segments, select, evidence
except ModuleNotFoundError as exc:
    if exc.name not in {"numpy","scipy","sklearn"}:raise
    np=None

@unittest.skipIf(np is None,"scientific dependencies installed in focused replay CI")
class SeedTests(unittest.TestCase):
    def fixture(self):
        return {"starts":np.arange(8)*50,"times":np.arange(550)*.02,
                "rows":np.ones((550,6)),"rank":np.array(["Squat"]*4+["Walk"]+["Squat"]*3),
                "confidence":np.array([.2,.4,.2,.2,.9,.2,.2,.2]),"margin":np.ones(8)*.2}
    def test_seed_and_competing_class_barrier(self):
        r=self.fixture();a=seed_segments(r,"Squat",(.15,.05,.35,3))
        self.assertEqual(len(a),1)
        self.assertAlmostEqual(a[0]["end"]-a[0]["start"],4.)
        self.assertAlmostEqual(a[0]["start"],1.5)
        self.assertEqual(seed_segments(r,"Squat",(.15,.05,.55,3)),[])
    def test_missing_window_barrier(self):
        r=self.fixture();r["starts"][4:]+=50
        with self.assertRaisesRegex(ValueError,"noncontiguous"):
            seed_segments(r,"Squat",(.15,.05,.35,3))
    def test_incomplete_and_unscored_not_support(self):
        t={"label":"Squat","start":0.,"end":5.}
        s={"person":1,"pred":[{"label":"Squat","truth":t,"completeTruth":False,"scored":True},
                              {"label":"Squat","truth":t,"completeTruth":True,"scored":False}]}
        self.assertEqual(evidence([s],"Squat"),{"good":0,"people":0,"wrong":1,"unknown":1})
    def test_veto(self):
        b={"truthSets":20,"correctNames":4,"jointNameF1":.2,"wrongOrUnmatchedNames":2,
           "backgroundFalseNames":0,"otherExerciseFalseNames":1,"unscoredPredictions":0,
           "withinOneCounts":1,"exactCounts":1,"wrongCounts":0}
        c={**b,"correctNames":5,"jointNameF1":.25}
        self.assertTrue(select(b,c))
        self.assertFalse(select(b,{**c,"wrongOrUnmatchedNames":3}))
        self.assertFalse(select(b,{**c,"exactCounts":0}))
        self.assertFalse(select(b,{**c,"unscoredPredictions":1}))
        self.assertFalse(select(b,b))
