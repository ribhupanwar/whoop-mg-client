import unittest
try:
    import numpy as np
    from tools.research_activity_recofit_boundary_rescue import correction,add_rescues,rescue_support,boundary_examples,veto
except ModuleNotFoundError as exc:
    if exc.name not in {"numpy","scipy","sklearn"}:raise
    np=None

@unittest.skipIf(np is None,"scientific dependencies installed by focused CI")
class BoundaryRescueTests(unittest.TestCase):
    def test_measured_correction_and_overlap_veto(self):
        t=np.arange(1000)*.02;r=np.ones((1000,6))
        p={"start":3.,"end":12.,"raw":r[150:600],"label":"Squat"}
        q=correction(r,t,p,np.array([-2.,3.]),1.,0.,20.)
        self.assertAlmostEqual(q["start"],1.)
        self.assertAlmostEqual(q["end"],15.)
        self.assertEqual(len(q["raw"]),700)
        self.assertEqual(correction(r,t,p,np.array([-2.,3.]),1.,0.,14.)["end"],12.)
        t[500:]+=1
        with self.assertRaisesRegex(ValueError,"run"):correction(r,t,p,np.array([0.,0.]),1.,0.,20.)
    def test_rescue_cannot_replace_guard(self):
        s={"person":1,"annotations":[{"start":1.,"end":10.,"label":"Squat","reps":5},
                                     {"start":12.,"end":20.,"label":"Press","reps":6}]}
        p={"start":1.,"end":10.,"label":"Squat","quality":.8,"conditional":.8,"margin":.3,
           "background":.02,"confidence":.64,"raw":np.ones((450,6)),"runStart":0.,"runEnd":25.}
        rival={**p,"label":"Press","quality":.7,"conditional":.6,"confidence":.42}
        extra={**rival,"start":12.,"end":20.}
        rows=add_rescues([(s,[p,rival,extra],[])],["Squat","Press"],{"Press":(.55,.4,.15,.15)})
        self.assertEqual([a["label"] for a in rows[0]["pred"]],["Squat","Press"])
        self.assertEqual(rescue_support(rows,"Press"),{"good":1,"people":1,"wrong":0,"unknown":0})
    def test_training_only(self):
        with self.assertRaisesRegex(ValueError,"split"):boundary_examples([{"split":"test"}],["Squat"],[28])
    def test_count_error_veto(self):
        q={"truthSets":20,"correctNames":5,"jointNameF1":.3,"wrongOrUnmatchedNames":2,
           "backgroundFalseNames":0,"otherExerciseFalseNames":0,"unscoredPredictions":0,"wrongCounts":0}
        c={"exact":0,"withinOne":0,"outsideOne":0,"wrongOrUnscored":0}
        b={"nameAndLegacy":q,"combinedCount":c}
        good={"nameAndLegacy":{**q,"correctNames":6,"jointNameF1":.35},"combinedCount":c}
        self.assertTrue(veto(b,good))
        self.assertFalse(veto(b,{**good,"combinedCount":{**c,"outsideOne":1}}))
        self.assertFalse(veto(b,b))
