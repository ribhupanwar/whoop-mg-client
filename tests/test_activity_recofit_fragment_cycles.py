import unittest
try:
    import numpy as np
    from tools.research_activity_recofit_fragment_cycles import merge_fragments, cycle_rows, training_cycles, better
except ModuleNotFoundError as exc:
    if exc.name not in {"numpy","scipy","sklearn"}:raise
    np=None

@unittest.skipIf(np is None,"scientific dependencies installed in focused replay CI")
class FragmentTests(unittest.TestCase):
    def fixture(self):
        starts=np.arange(10)*50;ts=np.arange(650)*.02;raw=np.ones((650,6))
        r={"starts":starts,"times":ts,"rows":raw,"classes":["Squat","Press","@background"],
           "posterior":np.tile([.7,.2,.1],(10,1))}
        r["posterior"][3:5]=[.35,.4,.25]
        def seg(i,j,label="Squat"):
            lo=starts[i]+75;hi=starts[j-1]+125
            return {"start":float(ts[lo]),"end":float(ts[hi-1]+.02),"label":label,"raw":raw[lo:hi],
                    "runStart":0.,"runEnd":float(ts[-1]+.02)}
        return r,[seg(0,3),seg(5,10)]
    def test_two_supported_cells_merge(self):
        r,p=self.fixture()
        q=merge_fragments(r,p,{"Squat":(2,.2,.55,.45)},["Squat","Press"])
        self.assertEqual(len(q),1)
        self.assertEqual(q[0]["bridgeCells"],2)
        self.assertEqual(len(q[0]["raw"]),500)
        self.assertAlmostEqual(q[0]["end"]-q[0]["start"],10.)
    def test_background_strong_rival_and_gap_veto(self):
        r,p=self.fixture()
        self.assertEqual(len(merge_fragments(r,p,{"Squat":(1,.2,.55,.45)},["Squat","Press"])),2)
        r["posterior"][3]=[.35,.2,.45]
        self.assertEqual(len(merge_fragments(r,p,{"Squat":(2,.2,.55,.45)},["Squat","Press"])),2)
        r["posterior"][3]=[.3,.6,.1]
        self.assertEqual(len(merge_fragments(r,p,{"Squat":(2,.2,.35,.45)},["Squat","Press"])),2)
    def test_missing_evidence_rejected(self):
        r,p=self.fixture();r["starts"][5:]+=50
        with self.assertRaisesRegex(ValueError,"contiguous"):merge_fragments(r,p,{},["Squat","Press"])
    def test_wrong_or_incomplete_truth_not_silently_dropped(self):
        r,p=self.fixture()
        a={**p[0],"truth":None,"scored":False,"completeTruth":False}
        out=cycle_rows([{"person":1,"pred":[a]}],{},"cal")
        self.assertEqual(len(out),1)
        self.assertIsNone(out[0]["reps"])
        self.assertFalse(out[0]["scored"])
        with self.assertRaisesRegex(ValueError,"split"):training_cycles([{"split":"test"}],["Squat"])
