import unittest
try:
    import numpy as np
    from tools import research_activity_recgym as base
    from tools import research_activity_recgym_robust as robust
except ModuleNotFoundError as exc:
    if exc.name not in {"numpy","scipy","sklearn"}:raise
    np=None


@unittest.skipIf(np is None,"scientific dependencies installed in focused CI")
class RecGymRobustTests(unittest.TestCase):
    def row(self, person, truth, guesses, confidence=.99, split="cal", day=1):
        truth=np.asarray(truth)
        p=np.full((len(truth),len(base.LABELS)),(1-confidence)/(len(base.LABELS)-1))
        p[np.arange(len(truth)),guesses]=confidence
        order=np.argsort(-p,axis=1); ix=np.arange(len(p))
        return {"person":person,"day":day,"split":split,"truth":truth,
                "posterior":p,"rank":order[:,0],"confidence":p[ix,order[:,0]],
                "margin":p[ix,order[:,0]]-p[ix,order[:,1]],"pure":np.ones(len(p),bool)}

    def test_trailing_only_and_session_reset(self):
        r=self.row(7,[0,9,9],[0,9,9])
        s=self.row(7,[1,1,1],[1,1,1],day=2)
        p=robust.trailing_posterior(r["posterior"],3)
        np.testing.assert_allclose(p[0],r["posterior"][0])
        np.testing.assert_allclose(p[1],r["posterior"][:2].mean(axis=0))
        rows=robust.smooth([r,s],3)
        self.assertEqual(int(rows[1]["rank"][0]),1)
        with self.assertRaises(ValueError):robust.trailing_posterior(r["posterior"],2)
        with self.assertRaises(ValueError):robust.trailing_posterior(r["posterior"]*2,1)

    def test_robust_good_and_reject_per_person_failure(self):
        y=[0]*40+[9]*40
        good=self.row(7,y,y)
        other=self.row(8,y,y)
        policy=robust.calibrate([good,other])
        self.assertTrue(policy["qualified"])
        self.assertEqual(policy["horizon"],1)
        # Person 7 dominates pooled counts, hiding person 8's all-null error.
        y_large=[0]*4000+[9]*4000
        large=self.row(7,y_large,y_large)
        bad=self.row(8,y,[9]*80)
        naive=base.window_metrics([large,bad],(.8,.15))
        self.assertGreaterEqual(naive["workoutPrecision"],.90)
        self.assertLessEqual(naive["nullFalseRate"],.02)
        policy=robust.calibrate([large,bad])
        self.assertFalse(policy["qualified"])
        self.assertEqual(policy["gate"],robust.REJECT)
        self.assertEqual(robust.report([large,bad],policy)["pooled"]["acceptedWorkout"],0)

    def test_pipeline_calibrates_before_opening_test(self):
        from unittest.mock import patch
        rows=[]
        for person in range(1,11):
            truth=np.repeat(np.arange(len(base.LABELS)),24)
            # Distinguishable synthetic class features, not measured accuracy.
            codes=np.repeat(np.eye(len(base.LABELS)),24,axis=0)
            features={k:np.pad(codes,((0,0),(0,n-codes.shape[1])))
                      for k,n in (("motion",20),("hybrid",44))}
            rows.append({"person":person,"day":1,"split":base.ROLE[person],
                         "truth":truth,"pure":np.ones(len(truth),bool),"features":features})
        order=[]
        original=robust.calibrate
        def calibrate(cal):
            order.append("calibrate")
            return original(cal)
        def prepare(s):
            order.append(s["split"])
            return s
        with patch.object(base,"prepare",side_effect=prepare),patch.object(robust,"calibrate",side_effect=calibrate):
            report=base.evaluate_streams(rows,{"synthetic":True})
        import json
        json.dumps(report,allow_nan=False)  # Actual CI failure was a NumPy scalar in the report.
        self.assertEqual(order.count("calibrate"),2)
        self.assertLess(max(i for i,x in enumerate(order) if x=="calibrate"),order.index("test"))
        self.assertIn(report["participantRobustSelectedFromCalibration"],("motion","hybrid"))
        for mode in ("motion","hybrid"):
            result=report["results"][mode]["participantRobust"]
            self.assertEqual(set(result["test"]["byPerson"]),{"9","10"})
            self.assertEqual(set(result["calibration"]["byPerson"]),{"7","8"})
            self.assertFalse(result["productionEligible"])

    def test_no_leakage_duplicate_sessions_or_missing_negative(self):
        y=[0]*40+[9]*40
        r=self.row(7,y,y); s=self.row(8,y,y)
        with self.assertRaisesRegex(ValueError,"calibration"):robust.calibrate([r,{**s,"split":"test"}])
        with self.assertRaisesRegex(ValueError,"duplicate"):robust.calibrate([r,s,r])
        with self.assertRaisesRegex(ValueError,"calibration"):robust.calibrate([r,{**s,"person":9}])
        q=robust.calibrate([r,self.row(8,[9]*40,[9]*40)])
        self.assertFalse(q["qualified"])
        policy=robust.calibrate([r,s])
        t=[self.row(i,y,y,split="test") for i in (9,10)]
        q=robust.evaluate_model([r,s],t,policy)
        self.assertEqual(q["test"]["pooled"]["correctWorkout"],80)
        self.assertFalse(q["productionEligible"])
        with self.assertRaisesRegex(ValueError,"held-out"):robust.evaluate_model([r,s],t[:1],policy)

if __name__=="__main__":unittest.main()
