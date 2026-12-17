import unittest
try:
    import numpy as np
    from tools.research_activity_recofit_two_stage import allowed,weights,quality_label,decode,nonregression,samples,VALID
    from tools import research_activity_recofit_center_labels as center
except ModuleNotFoundError as exc:
    if exc.name not in {"numpy","scipy","sklearn"}:raise
    np=None

@unittest.skipIf(np is None,"scientific dependencies installed in focused CI")
class TwoStageTests(unittest.TestCase):
    def test_quality_is_distinct_from_name(self):
        self.assertEqual(quality_label("Squat",["Squat"]),VALID)
        self.assertEqual(quality_label("@background",["Squat"]),"@background")
        self.assertEqual(quality_label("@fragment",["Squat"]),"@fragment")
        a={"quality":.8,"conditional":.7,"margin":.3,"background":.02}
        self.assertTrue(allowed(a,(.55,.4,.15,.05)))
        self.assertFalse(allowed({**a,"quality":.2},(.55,.4,.15,.05)))
        self.assertFalse(allowed({**a,"background":.06},(.55,.4,.15,.05)))
    def test_equal_person_class_weight(self):
        w=weights([1,1,1,2],["A","A","A","A"])
        self.assertAlmostEqual(w[:3].sum(),w[3])
    def test_training_only(self):
        with self.assertRaisesRegex(ValueError,"split"):samples([{"split":"test"}],["Squat"],[8])
    def test_false_background_veto(self):
        q={**center.V342_CAL,"correctNames":25,"jointNameF1":.3}
        self.assertTrue(nonregression(q))
        self.assertFalse(nonregression({**q,"backgroundFalseNames":1}))
        self.assertFalse(nonregression({**q,"unscoredPredictions":2}))
    def test_per_class_gate_before_nonoverlap(self):
        s={"person":1,"annotations":[{"start":1.,"end":10.,"label":"Squat","reps":5}]}
        p={"start":1.,"end":10.,"label":"Squat","quality":.8,"conditional":.6,
           "confidence":.48,"margin":.3,"background":.01,"runStart":0.,"runEnd":20.,
           "raw":np.ones((450,6))}
        rival={**p,"label":"Press","confidence":.7}
        out=decode([(s,[rival,p],[])],["Squat","Press"],per_class={"Squat":(.55,.4,.15,.05)})
        self.assertEqual(len(out[0]["pred"]),1)
        self.assertEqual(out[0]["pred"][0]["label"],"Squat")
        self.assertEqual(out[0]["pred"][0]["truth"]["label"],"Squat")
