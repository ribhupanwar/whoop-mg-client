import unittest
try:
    import numpy as np
    from tools import research_activity_recgym as base
    from tools import research_activity_recgym_robust as robust
    from tools import research_activity_recgym_segments as segments
except ModuleNotFoundError as exc:
    if exc.name not in {"numpy","scipy","sklearn"}:raise
    np=None


@unittest.skipIf(np is None,"scientific dependencies installed in focused CI")
class RecGymSegmentTests(unittest.TestCase):
    seed={"horizon":1,"gate":(.80,.25),"qualified":True}

    def row(self,person,truth,guesses,confidences,split="cal",day=1):
        p=np.array([np.full(len(base.LABELS),(1-c)/(len(base.LABELS)-1))
                    for c in confidences])
        p[np.arange(len(p)),guesses]=confidences
        return {"person":person,"day":day,"split":split,"truth":np.asarray(truth),
                "posterior":p,"pure":np.ones(len(p),bool)}

    def test_supported_gap_and_vetoes(self):
        truth=[0,9,9,9,9,9,0]
        row=self.row(7,truth,truth,[.99,.99,.99,.68,.99,.99,.99])
        out,count=segments.decode([row],self.seed,1,.65)
        self.assertEqual(count,1)
        np.testing.assert_array_equal(out[0]["rank"],truth)
        for guesses,confidence,max_gap,support in [
            ([0,9,9,0,9,9,0],[.99,.99,.99,.68,.99,.99,.99],1,.65),
            ([0,9,9,9,1,1,0],[.99,.99,.99,.68,.99,.99,.99],1,.65),
            (truth,[.99,.99,.99,.68,.99,.99,.99],1,.75),
            (truth,[.99,.99,.99,.99,.99,.99,.99],1,.65),
            (truth,[.99,.99,.99,.68,.99,.99,.99],0,.65),
            (truth,[.99,.99,.68,.68,.99,.99,.99],1,.65),
        ]:
            r=self.row(7,truth,guesses,confidence)
            _,n=segments.decode([r],self.seed,max_gap,support)
            self.assertEqual(n,0)

    def test_no_cross_session_and_no_truth_inference(self):
        a=self.row(7,[9]*4,[9]*4,[.99,.99,.68,.68])
        b=self.row(7,[9]*4,[9]*4,[.99]*4,day=2)
        x,n=segments.decode([a,b],self.seed,3,.65)
        self.assertEqual(n,0)
        r=self.row(7,[0,0,0,0,0],[9]*5,[.99,.99,.68,.99,.99])
        q={**r,"truth":np.array([9]*5)}
        p1,n1=segments.decode([r],self.seed,1,.65)
        p2,n2=segments.decode([q],self.seed,1,.65)
        np.testing.assert_array_equal(p1[0]["rank"],p2[0]["rank"])
        self.assertEqual(n1,n2)
        with self.assertRaisesRegex(ValueError,"unqualified"):
            segments.decode([r],{**self.seed,"qualified":False},1,.65)

    def test_calibration_segment_improvement_and_safety(self):
        truth=([0]*20+[9]*9)*6
        conf=([.99]*20+[.99]*4+[.68]+[.99]*4)*6
        rows=[self.row(p,truth,truth,conf) for p in (7,8)]
        policy=segments.calibrate(rows,self.seed)
        self.assertTrue(policy["qualified"])
        self.assertEqual(policy["maxGap"],1)
        a=segments.report(rows,self.seed,{"maxGap":0,"support":.75})
        b=segments.report(rows,self.seed,policy)
        self.assertGreater(b["spans"]["jointNameF1"],a["spans"]["jointNameF1"])
        self.assertEqual(b["pooled"]["falseWorkoutOnNull"],0)
        self.assertEqual(b["filledWindows"],12)
        self.assertEqual(b["spans"]["matchedOnlyStartMAEGridSeconds"],0)
        self.assertEqual(b["spans"]["matchedOnlyEndMAEGridSeconds"],0)
        with self.assertRaisesRegex(ValueError,"calibration"):
            segments.calibrate([rows[0],{**rows[1],"split":"test"}],self.seed)
        test=[{**r,"person":r["person"]+2,"split":"test"} for r in rows]
        report=segments.evaluate_model(rows,test,self.seed,policy)
        self.assertFalse(report["independentHoldout"])
        self.assertFalse(report["productionEligible"])

if __name__=="__main__":unittest.main()
