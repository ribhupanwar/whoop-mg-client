import unittest
import numpy as np
from tools.research_activity_failure_funnel import failure_stage, audit_session

GUARD=(.75,.55,.15,.15)
TRUTH={"start":0.,"end":10.,"label":"pushup"}


def row(**kw):
    d=dict(begin=[0.],end=[10.],label=["pushup"],quality=[.8],conditional=[.7],margin=[.2],background=[.1])
    d.update(kw)
    return {k:np.asarray(v) for k,v in d.items()}


class Funnel(unittest.TestCase):
    def test_stages(self):
        cases=[("no_geometry",row(begin=[20.],end=[30.])),
               ("wrong_top_label",row(label=["row"])),("quality_gate",row(quality=[.5])),
               ("name_gate",row(conditional=[.4])),("margin_gate",row(margin=[.1])),
               ("background_gate",row(background=[.2])),("suppression_or_matching",row())]
        for expected,e in cases:
            with self.subTest(expected=expected):self.assertEqual(failure_stage(TRUTH,[e],False,GUARD),expected)
    def test_correct(self):
        self.assertEqual(failure_stage(TRUTH,[row()],True,GUARD),"correct")
    def test_no_geometry(self):
        self.assertEqual(failure_stage(TRUTH,[],False,GUARD),"no_geometry")
    def test_no_mix_between_proposals(self):
        e=[row(quality=[.5]),row(conditional=[.4])]
        self.assertEqual(failure_stage(TRUTH,e,False,GUARD),"name_gate")
    def test_deduplicate_one_to_one(self):
        other=dict(TRUTH)
        counts=audit_session([TRUTH,other],[row()],[{"label":"pushup","truth":TRUTH}],GUARD)
        self.assertEqual(counts["pushup"]["correct"],1)
        self.assertEqual(counts["pushup"]["suppression_or_matching"],1)
    def test_bad_truth(self):
        with self.assertRaises(ValueError):failure_stage(dict(TRUTH,end=0.),[],False,GUARD)

if __name__=="__main__":unittest.main()
