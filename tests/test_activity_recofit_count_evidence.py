import unittest
try:
    import numpy as np
    from tools.research_activity_recofit_count_evidence import peaks,agree,bank,score,qualifies,fit
except ModuleNotFoundError as exc:
    if exc.name not in {"numpy","scipy","sklearn"}:raise
    np=None

@unittest.skipIf(np is None,"scientific dependencies installed in focused replay CI")
class CountEvidenceTests(unittest.TestCase):
    def test_periodic_motion_and_static(self):
        t=np.arange(120)/10.
        q=peaks(np.sin(np.pi*t))
        self.assertIsNotNone(q)
        self.assertEqual(len(q["peaks"]),6)
        self.assertEqual(agree(q,q),6)
        self.assertIsNone(peaks(np.zeros(120)))
        self.assertEqual(bank(np.zeros((600,6))),{})
    def test_disagreement_not_a_consensus(self):
        a={"peaks":np.array([5,25,45]),"lag":20}
        b={"peaks":np.array([5,25,45,65]),"lag":20}
        self.assertIsNone(agree(a,b))
        self.assertIsNone(agree(a,{"peaks":np.array([5,30,56]),"lag":25}))
        self.assertEqual(agree(a,{"peaks":np.array([8,28,48]),"lag":20}),3)
        self.assertIsNone(agree(a,{"peaks":np.array([5,29,53]),"lag":24}))
    def test_count_errors_and_median_control(self):
        r={"person":1,"label":"Squat","truthLabel":"Squat","reps":8,
           "completeTruth":True,"scored":True,"estimates":{"motion":8}}
        q=score([r,{**r,"person":2},{**r,"person":2,"reps":10,"estimates":{"motion":10}}],{"Squat":"motion"},{"Squat":10})
        self.assertTrue(qualifies(q))
        self.assertEqual(q["nonmedianExact"],2)
        self.assertEqual(q["medianExactSameIntervals"],1)
        q=score([r,{**r,"person":2},{**r,"person":2,"completeTruth":False}],{"Squat":"motion"},{"Squat":10})
        self.assertEqual(q["wrongRoute"],1)
        self.assertFalse(qualifies(q))
    def test_training_split_only(self):
        with self.assertRaisesRegex(ValueError,"split"):fit([{"split":"test"}])
