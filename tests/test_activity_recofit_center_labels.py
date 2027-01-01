import unittest
try:
    import numpy as np
    from tools.research_activity_recofit_center_labels import center_labels, center_training, no_fragment_count, acceptable, V342_CAL
except ModuleNotFoundError as exc:
    if exc.name not in {"numpy","scipy","sklearn"}:raise
    np=None

@unittest.skipIf(np is None,"scientific dependencies installed in focused CI")
class CenterTests(unittest.TestCase):
    def test_decision_cell_boundary_labels(self):
        starts=np.arange(7)*50
        times=np.arange(500)*.02
        a=[{"start":2.,"end":5.,"label":"Squat"},{"start":5.,"end":7.,"label":"Non-Exercise"}]
        # 1.5–2.5 and 4.5–5.5 straddle a boundary and remain unknown.
        self.assertEqual(list(center_labels(starts,times,a,["Squat"])),
                         [None,"Squat","Squat",None,"@background",None,None])
    def test_unknown_marker_no_background(self):
        starts=np.array([0,50])
        self.assertEqual(list(center_labels(starts,np.arange(250)*.02,[{"start":0,"end":5,"label":"Tap Left Device"}],["Squat"])),[None,None])
    def test_training_only(self):
        with self.assertRaisesRegex(ValueError,"split"):center_training([{"split":"test"}],["Squat"])
    def test_fragments_not_correct_sets(self):
        t={"label":"Squat","start":0.,"end":10.}
        p={"truth":None,"scored":True,"label":"Squat","start":0.,"end":3.}
        q=no_fragment_count([{"truth":[t],"pred":[p]}],["Squat"])
        self.assertEqual(q["unmatchedSameLabelOverlap"],1)
    def test_calibration_reference_veto(self):
        b=V342_CAL
        self.assertFalse(acceptable(b,b))
        c={**b,"correctNames":20,"jointNameF1":.20}
        self.assertTrue(acceptable(b,c))
        self.assertFalse(acceptable(b,{**c,"wrongOrUnmatchedNames":29}))
