import unittest
try:
    import numpy as np
    from tools.research_activity_recofit_window_v336 import (
        descriptors, pure_labels, segments, match, role, metrics,
        supported, BACKGROUND, BG, label_of, count_candidates,
    )
except ModuleNotFoundError as exc:
    if exc.name not in {"numpy","scipy","sklearn"}:raise
    np=None

@unittest.skipIf(np is None,"scientific dependencies installed by focused replay CI")
class WindowTests(unittest.TestCase):
    def test_finite_and_pure(self):
        raw=np.ones((400,6))
        starts,x=descriptors(raw)
        self.assertEqual(x.shape,(5,96))
        self.assertTrue(np.isfinite(x).all())
        t=np.arange(400)*.02
        y=pure_labels(starts,t,[{"label":"Squat","start":0.,"end":4.}],["Squat"])
        self.assertEqual(list(y),["Squat",None,None,None,None])
    def test_unknown_breaks_segment(self):
        r={"starts":np.arange(6)*50,"times":np.arange(450)*.02,
           "rows":np.ones((450,6)),"rank":np.array(["Squat"]*6),
           "confidence":np.array([.9,.9,.1,.9,.9,.9]),"margin":np.ones(6)}
        s=segments(r,["Squat"],{"Squat":{"floor":.8,"margin":.1}},2)
        self.assertEqual(len(s),2)
        self.assertLess(s[0]["end"],s[1]["start"])
    def test_split_and_label_support(self):
        self.assertEqual([role(p) for p in (5,6,7)],["test","cal","train"])
        v=[{"person":p,"split":role(p),"annotations":[{"label":"Squat","start":0,"end":10}]} for p in (2,3,4,7,1,6,5)]
        self.assertEqual(supported(v),["Squat"])
        self.assertEqual(supported([x for x in v if x["split"]!="cal"]),[])
        self.assertEqual(label_of("Non-Exercise",["Squat"]),BG)
        self.assertIsNone(label_of("Tap Right Device",["Squat"]))
    def test_one_to_one_and_abstention(self):
        a={"start":0,"end":10,"label":"Squat","reps":5}
        p=[{"start":0,"end":10},{"start":1,"end":10}]
        self.assertEqual(len(match(p,[a])),1)
        s=[{"truth":[a],"pred":[{"truth":None,"scored":False,"label":"Squat","negative":False,"other":False}]}]
        q=metrics(s,["Squat"])
        self.assertEqual(q["truthSets"],1)
        self.assertEqual(q["unscoredPredictions"],1)
        self.assertEqual(q["wrongOrUnmatchedNames"],0)
        self.assertEqual(count_candidates(np.zeros((250,6))),[None]*12)

    def test_partial_truth_never_qualifies_count(self):
        from tools.research_activity_recofit_window_v336 import collected
        # Eight seconds of observed motion overlap a ten-second label,
        # but the annotation begins outside this particular sensor run.
        ts=3.+np.arange(400)*.02
        run={"starts":np.arange(5)*50,"times":ts,
             "rows":np.ones((400,6)),"rank":np.array(["Squat"]*5),
             "confidence":np.ones(5),"margin":np.ones(5)}
        s={"person":1,"runs":[run],"annotations":[{"label":"Squat","start":2.,"end":11.,"reps":5}]}
        out=collected([s],["Squat"],{"Squat":{"floor":.8,"margin":.1}},2)
        self.assertEqual(len(out[0]["pred"]),1)
        self.assertIsNotNone(out[0]["pred"][0]["truth"])
        self.assertFalse(out[0]["pred"][0]["completeTruth"])
