import unittest
try:
    import numpy as np
    from tools import research_activity_recgym as base
    from tools import research_activity_recgym_anchor_edges as edges
except ModuleNotFoundError as exc:
    if exc.name not in {"numpy","scipy","sklearn"}:
        raise
    np=None


@unittest.skipIf(np is None,"scientific dependencies required")
class AnchorEdgeTests(unittest.TestCase):
    seed={"horizon":1,"gate":(.80,.25),"qualified":True}
    segment={"maxGap":0,"support":.75,"qualified":True}

    def row(self,person,bad=False,split="cal",day=1):
        truth=np.array(([0]*20+[9]*9)*6)
        guess=truth.copy()
        conf=np.array(([.99]*20+[.68]*3+[.99]*3+[.68]*3)*6)
        if bad:
            truth[20:23]=0
        posterior=np.repeat(((1-conf)/(len(base.LABELS)-1))[:,None],
                            len(base.LABELS),axis=1)
        posterior[np.arange(len(conf)),guess]=conf
        return {"person":person,"day":day,"split":split,"truth":truth,
                "pure":np.ones(len(conf),bool),"posterior":posterior}

    def test_calibrate_recovers_edges(self):
        rows=[self.row(7),self.row(8)]
        policy=edges.calibrate(rows,self.seed,self.segment)
        self.assertTrue(policy["qualified"])
        self.assertEqual(policy["extent"],3)
        report=edges.report(rows,self.seed,self.segment,policy)
        self.assertEqual(report["recoveredWindows"],72)
        self.assertEqual(report["candidate"]["spans"]["jointNameF1"],1.)
        self.assertEqual(report["candidate"]["pooled"]["falseWorkoutOnNull"],0)

    def test_false_null_veto(self):
        policy=edges.calibrate([self.row(7),self.row(8,bad=True)],self.seed,self.segment)
        self.assertFalse(policy["qualified"])
        self.assertEqual(policy["extent"],0)

    def test_no_truth_and_no_cross_session(self):
        r=self.row(7)
        policy={"extent":3,"floor":.65,"qualified":True}
        a=edges.decode([r],self.seed,self.segment,policy)[0]["rank"]
        b=edges.decode([{**r,"truth":np.zeros_like(r["truth"])}],
                       self.seed,self.segment,policy)[0]["rank"]
        np.testing.assert_array_equal(a,b)
        short={**r,"posterior":r["posterior"][20:23],"truth":r["truth"][20:23],
               "pure":r["pure"][20:23]}
        p=edges.decode([short,{**r,"day":2}],self.seed,self.segment,policy)
        np.testing.assert_array_equal(p[0]["rank"],[-1]*3)

    def test_raw_competing_label_veto(self):
        r=self.row(7)
        p=r["posterior"].copy()
        p[22,9],p[22,1]=p[22,1],p[22,9]
        r={**r,"posterior":p}
        out=edges.decode([r],self.seed,self.segment,
                         {"extent":3,"floor":.65,"qualified":True})[0]["rank"]
        np.testing.assert_array_equal(out[20:23],[-1]*3)

    def test_reused_development_boundary(self):
        cal=[self.row(7),self.row(8)]
        dev=[self.row(9,split="test"),self.row(10,split="test")]
        out=edges.evaluate_model(cal,dev,self.seed,self.segment,
                                 edges.calibrate(cal,self.seed,self.segment))
        self.assertFalse(out["independentHoldout"])
        self.assertFalse(out["productionEligible"])
        with self.assertRaisesRegex(ValueError,"test"):
            edges.evaluate_model(cal,cal,self.seed,self.segment,
                                 edges.calibrate(cal,self.seed,self.segment))


if __name__=="__main__":unittest.main()
