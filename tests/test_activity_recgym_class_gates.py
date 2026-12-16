import unittest
try:
    import numpy as np
    from tools import research_activity_recgym as base
    from tools import research_activity_recgym_class_gates as gates
except ModuleNotFoundError as exc:
    if exc.name not in {"numpy", "scipy", "sklearn"}:
        raise
    np = None


@unittest.skipIf(np is None, "scientific dependencies required")
class ClassGateTests(unittest.TestCase):
    seed = {"horizon": 1, "gate": (.80, .25), "qualified": True}
    segments = {"maxGap": 0, "support": .75, "qualified": True}

    def row(self, person, *, wrong=False, split="cal", day=1):
        truth = np.asarray(([0]*20 + [9]*9)*6)
        guess = truth.copy()
        confidence = np.asarray(([.99]*20 + [.99]*3 + [.68]*3 + [.99]*3)*6)
        if wrong:
            guess[5] = 9
            confidence[5] = .68
        p = np.repeat(((1-confidence)/(len(base.LABELS)-1))[:, None],
                      len(base.LABELS), axis=1)
        p[np.arange(len(p)), guess] = confidence
        return {"person": person, "day": day, "split": split,
                "truth": truth, "pure": np.ones(len(p), dtype=bool),
                "posterior": p}

    def test_recover_without_replacing_accepted(self):
        rows = [self.row(7), self.row(8)]
        policy = gates.calibrate(rows, self.seed, self.segments)
        self.assertTrue(policy["qualified"])
        self.assertEqual(set(policy["gates"]), {"9"})
        result = gates.report(rows, self.seed, self.segments, policy)
        self.assertEqual(result["recoveredWindows"], 36)
        self.assertGreater(result["candidate"]["spans"]["jointNameF1"],
                           result["baseline"]["spans"]["jointNameF1"])
        self.assertEqual(result["candidate"]["pooled"]["falseWorkoutOnNull"], 0)
        self.assertEqual(result["candidate"]["byClass"]["Squat"]["recall"], 1.)
        self.assertEqual(result["candidate"]["byClass"]["Squat"]["precision"], 1.)

    def test_one_person_error_vetoes_class(self):
        rows = [self.row(7), self.row(8, wrong=True)]
        policy = gates.calibrate(rows, self.seed, self.segments)
        self.assertFalse(policy["qualified"])
        self.assertEqual(policy["gates"], {})

    def test_truth_not_used_in_decode(self):
        row = self.row(7)
        policy = gates.calibrate([row, self.row(8)], self.seed, self.segments)
        changed = {**row, "truth": np.zeros_like(row["truth"])}
        a = gates.decode([row], self.seed, self.segments, policy)
        b = gates.decode([changed], self.seed, self.segments, policy)
        np.testing.assert_array_equal(a[0]["rank"], b[0]["rank"])
        self.assertEqual(a[0]["rank"][0], 0)

    def test_unqualified_and_invalid_partitions(self):
        rows = [self.row(7), self.row(8)]
        invalid = {**self.seed, "qualified": False}
        self.assertFalse(gates.calibrate(rows, invalid, self.segments)["qualified"])
        with self.assertRaisesRegex(ValueError, "unqualified"):
            gates.decode(rows, invalid, self.segments,
                         {"gates": {"9": (.65, .15)}, "qualified": True})
        with self.assertRaisesRegex(ValueError, "duplicate"):
            gates.calibrate(rows + [rows[0]], self.seed, self.segments)
        with self.assertRaisesRegex(ValueError, "cal"):
            gates.calibrate([rows[0], self.row(8, split="test")],
                            self.seed, self.segments)

    def test_reused_development_never_independent(self):
        cal = [self.row(7), self.row(8)]
        policy = gates.calibrate(cal, self.seed, self.segments)
        dev = [self.row(9, split="test"), self.row(10, split="test")]
        result = gates.evaluate_model(cal, dev, self.seed, self.segments, policy)
        self.assertFalse(result["productionEligible"])
        self.assertFalse(result["independentHoldout"])
        self.assertEqual(result["reusedDevelopment"]["recoveredWindows"], 36)
        with self.assertRaisesRegex(ValueError, "test"):
            gates.evaluate_model(cal, cal, self.seed, self.segments, policy)


if __name__ == "__main__":
    unittest.main()
