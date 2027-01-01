import unittest
try:
    from tools.research_activity_count_crossfit import folds, filtered, fit_policies, select, name_safe, paired_diagnostic, count
except ModuleNotFoundError as exc:
    if exc.name not in {"numpy","scipy","sklearn"}:
        raise
    folds = None


@unittest.skipIf(folds is None, "scientific dependencies installed in focused replay CI")
class CrossfitTests(unittest.TestCase):
    def test_people_and_multiple_visits_are_disjoint(self):
        rows = [{"person":p,"split":"train","visit":v} for p in range(1,10) for v in range(2)]
        seen = []
        for fit, hold in folds(rows):
            self.assertFalse({s["person"] for s in fit} & {s["person"] for s in hold})
            self.assertEqual(len(fit),12)
            seen.extend((r["person"],r["visit"]) for r in hold)
        self.assertEqual(sorted(seen),sorted((r["person"],r["visit"]) for r in rows))

    def test_wrong_split_and_too_few_people(self):
        with self.assertRaisesRegex(ValueError,"training split"):
            list(folds([{"person":1,"split":"test"}]))
        with self.assertRaisesRegex(ValueError,"insufficient"):
            list(folds([{"person":1,"split":"train"}]))

    def test_wrong_routes_cannot_train_count(self):
        rows = [{"person":p,"split":"train","label":"curl","truthLabel":"curl",
                 "scored":True,"completeTruth":True,"reps":8,
                 "estimates":{"peak:accel:1":8,"agree:accel:1:gyro:1":8}}
                for p in range(3)]
        # Numerous mislabeled sets cannot cause a different learned policy.
        wrong = [{**r,"truthLabel":"row","reps":20,"estimates":{"bad":20}} for r in rows]
        policy, support = fit_policies(rows+wrong,{"curl":10})
        self.assertEqual(support["curl"]["sets"],3)
        self.assertNotIn("bad",policy.values())
        p, _ = fit_policies(rows+wrong,{"curl":10},True)
        self.assertEqual(p,{"curl":"agree:accel:1:gyro:1"})
        self.assertEqual(len(filtered(rows+wrong,True)),6)
        with self.assertRaisesRegex(ValueError,"training split"):
            fit_policies([{**rows[0],"split":"cal"}],{"curl":10})

    def test_pairing_same_measured_truth(self):
        import numpy as np
        from unittest.mock import patch
        raw = np.zeros((300,6))
        t = {"label":"curl","reps":6,"start":0.,"end":6.}
        p = {"label":"curl","truth":t,"scored":True,"completeTruth":True,
             "runStart":0.,"runEnd":6.,"raw":raw[50:250],"start":1.,"end":5.}
        sessions = [{"person":1,"split":"cal","runs":[{"times":np.arange(300)/50.,"rows":raw}]}]
        with patch.object(count,"bank",side_effect=lambda a:{"motion":len(a)//50}):
            q = paired_diagnostic(sessions,[{"person":1,"pred":[p]}],{"curl":"motion"},{"curl":8})
            self.assertEqual(q["bothHaveEstimate"],1)
            self.assertEqual(q["oraclePaired"]["exact"],1)
            self.assertEqual(q["inferredPaired"]["outsideOne"],1)
            self.assertEqual(q["meanAbsStartSeconds"],1.)
            self.assertEqual(q["meanAbsEndSeconds"],1.)
            with self.assertRaisesRegex(ValueError,"session mismatch"):
                paired_diagnostic(sessions,[{"person":2,"pred":[p]}],{"curl":"motion"},{"curl":8})

    def test_select_veto_and_safe_gain(self):
        n={"truthSets":20,"correctNames":10,"jointNameF1":.6,
           "wrongOrUnmatchedNames":1,"backgroundFalseNames":0,
           "otherExerciseFalseNames":0,"unscoredPredictions":0}
        q={"withinOne":0,"exact":0,"absoluteError":0,"wrongRoute":0,"outsideOne":0,"unscored":0}
        base={"0.0/oracle":{"qualified":q}}
        v={"qualified":dict(q,withinOne=3,exact=2,absoluteError=1)}
        self.assertTrue(name_safe(n,n))
        self.assertEqual(select({**base,"0.5/crossfit":v},{0.:n,.5:n}),"0.5/crossfit")
        self.assertEqual(select({**base,"0.5/crossfit":v},{0.:n,.5:dict(n,wrongOrUnmatchedNames=2)}),"0.0/oracle")
        bad={"qualified":dict(v["qualified"],outsideOne=1)}
        self.assertEqual(select({**base,"0.5/crossfit":bad},{0.:n,.5:n}),"0.0/oracle")


if __name__ == "__main__":
    unittest.main()
