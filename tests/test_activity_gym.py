import importlib.util
import unittest
from collections import Counter

from tools.benchmark_activity_gym import recgym, split, ulift


class GymIngestTests(unittest.TestCase):
    def test_recgym_wrist_transition_and_session_boundary(self):
        header = "Object,Session,Workout,Position,A_x,A_y,A_z,G_x,G_y,G_z,C_1\n"
        def row(s, y, pos="Wrist"):
            return f"1,{s},{y},{pos},1,2,3,4,5,6,999\n"
        stats = Counter()
        rows = list(recgym([header, row(1, "Null"), row(1, "Squat", "Calf"),
                            row(1, "Squat"), row(1, "Squat"), row(2, "Null"),
                            row(2, "Null")], stats, size=2))
        self.assertEqual([r[1] for r in rows], ["unknown_transition", "rest"])
        self.assertEqual(rows[0][2], ((1.,2.,3.,4.,5.,6.),)*2)
        self.assertEqual(stats["samples"], 5)

    def test_ulift_repeated_receipt_times_and_annotations(self):
        stats = Counter()
        rows = list(ulift(["1,100,1,2,3", "1,100,4,5,6",
                           "-1,101,-1,-1,0", "1,102,7,8,9",
                           "-2,103,-1,-1,0", "1,104,1,2,3",
                           "1,105,1,2,3", "1,106,1,2,3"],
                          "s", stats, size=3))
        self.assertEqual([r[1] for r in rows], ["unknown_transition", "rest"])
        self.assertEqual(rows[0][2][1], (4.,5.,6.))
        self.assertEqual(stats["same_receipt_ms"], 1)

    def test_ulift_gap_and_clock_reset(self):
        stats = Counter()
        rows = list(ulift(["1,100,1,2,3", "1,2000,4,5,6",
                           "1,1999,7,8,9", "1,2001,1,2,3"],
                          "s", stats, size=2))
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0][2][0], (7.,8.,9.))
        self.assertEqual(stats["clock_breaks"], 2)

    def test_ulift_bad_markers_and_zero_span(self):
        for rows in (["-2,1,-1,-1,0"], ["-1,1,-1,-1,0"],
                     ["-1,1,-1,-1,15"], ["1,1,nan,2,3"]):
            with self.assertRaises(ValueError):
                list(ulift(rows, "s", Counter(), size=2))
        stats = Counter()
        self.assertEqual(list(ulift(["1,10,1,2,3"]*2, "s", stats, size=2)), [])
        self.assertEqual(stats["zero_span_windows"], 1)

    def test_subject_split(self):
        rows = [(str(i), "rest", ()) for i in range(10) for _ in range(3)]
        groups = split(rows)
        subjects = [{r[0] for r in g} for g in groups]
        self.assertEqual(list(map(len, subjects)), [6,2,2])
        self.assertEqual(sum(map(len, groups)), 30)
        self.assertFalse(any(subjects[i] & subjects[j] for i in range(3) for j in range(i)))


@unittest.skipUnless(importlib.util.find_spec("torch"), "optional PyTorch")
class GymTemporalTests(unittest.TestCase):
    def test_three_axis_causal_training(self):
        import torch
        from whoop.accuracy.activity_temporal import TemporalNet, evaluate
        torch.set_num_threads(1)
        model = TemporalNet(2, channels=3)
        x = torch.randn(1,3,20)
        changed = x.clone()
        changed[:,:,10:] += 100
        self.assertTrue(torch.equal(model.encode(x)[:,:,:10],
                                    model.encode(changed)[:,:,:10]))
        def rows(s):
            return [(s, y, ((v,)*3,)*20) for y,v in (("rest",-2.),("squat",2.))
                    for _ in range(4)]
        result = evaluate(*map(rows, (1,2,3)), window_samples=20, channels=3, epochs=20)
        self.assertEqual((result["known"], result["closed"]), (8,8))
        with self.assertRaises(ValueError):
            evaluate(*map(rows, (1,2,3)), seconds=5, window_samples=20, channels=3)
