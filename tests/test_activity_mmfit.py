import hashlib
import io
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

from tools import mmfit_intake as intake

try:
    import numpy as np
    from tools import research_activity_mmfit as mm
except ModuleNotFoundError as exc:
    if exc.name not in {"numpy", "scipy", "sklearn"}:
        raise
    np = None


class IntakeTests(unittest.TestCase):
    def test_split_and_hr_census(self):
        participants = intake.development()
        self.assertEqual(sum(p in intake.TRAIN for p in participants.values()), 14)
        self.assertEqual(sum(p in intake.CAL for p in participants.values()), 2)
        self.assertEqual(set(participants.values()), {0, 1, 5, 6, 7, 8})
        self.assertEqual(set(f"w{i:02}" for i in range(21)) - set(participants),
                         {"w00", "w05", "w12", "w13", "w20"})
        pins = intake.manifest()
        self.assertEqual(len(pins), 58)
        self.assertEqual(sum(k.endswith("hr.npy") for k in pins), 10)
        self.assertFalse(any(k.startswith(("w18/", "w19/")) and "hr" in k for k in pins))
        for key in pins:
            self.assertIn(key.split("/")[0], participants)

    def test_overlap_is_fatal(self):
        with patch.object(intake, "TRAIN", intake.TRAIN | {7}):
            with self.assertRaises(ValueError):
                intake.development()

    def test_refuse_changed_directory_before_reading_records(self):
        with tempfile.TemporaryDirectory() as root:
            with self.assertRaises(ValueError):
                intake.acquire(Path(root), lambda a, b: b"changed")
            self.assertEqual(list(Path(root).iterdir()), [])

    def test_download_only_allowlisted_ranges_and_verify_cache(self):
        buffer = io.BytesIO()
        name = "w01/w01_labels.csv"
        with zipfile.ZipFile(buffer, "w", zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("mm-fit/w00/unused", b"ignore")
            archive.writestr("mm-fit/" + name, b"abc")
            archive.writestr("mm-fit/w20/unused", b"ignore")
        raw = buffer.getvalue()
        with zipfile.ZipFile(buffer) as archive:
            lo, hi = [f.header_offset for f in archive.infolist()[1:]]
            directory = archive.start_dir
        calls = []

        def fetch(a, b):
            calls.append((a, b))
            return raw[a:b]

        pins = {name: hashlib.sha256(b"abc").hexdigest()}
        with (tempfile.TemporaryDirectory() as root,
              patch.object(intake, "manifest", return_value=pins),
              patch.multiple(intake, SIZE=len(raw), DIRECTORY_SIZE=len(raw)-directory,
                             DIRECTORY_SHA=hashlib.sha256(raw[directory:]).hexdigest())):
            self.assertEqual(intake.acquire(Path(root), fetch), 1)
            self.assertEqual(calls, [(directory, len(raw)), (lo, hi)])
            path = Path(root) / name
            self.assertEqual(path.read_bytes(), b"abc")
            path.write_bytes(b"bad")
            with self.assertRaises(ValueError):
                intake.acquire(Path(root), fetch)
            self.assertEqual(path.read_bytes(), b"bad")


@unittest.skipIf(np is None, "MM-Fit replay requires numpy, scipy and scikit-learn")
class ReplayTests(unittest.TestCase):
    def test_never_open_final_member(self):
        with patch.object(Path, "read_bytes", side_effect=AssertionError):
            with self.assertRaises(KeyError):
                mm.session(Path("."), {}, "w05")

    def test_no_leakage_between_folds(self):
        a = mm.Session(7, None, None, [], {})
        with self.assertRaises(ValueError):
            mm.train([a])
        with self.assertRaises(ValueError):
            mm.cross_validate([a])
        with self.assertRaises(ValueError):
            mm.evaluate({"people": [7], "evaluation": {7}}, [a], 4)
        with self.assertRaises(ValueError):
            mm.train([mm.Session(0, None, None, [], {})], held_out=0)

    def test_camera_labels_include_both_frames(self):
        acc = np.array([[1, 100], [2, 200], [2, 250], [3, 300]])
        self.assertEqual(mm.annotations("1,2,3,squats", acc, 100),
                         [mm.Set(0, 2, "squats", 3)])
        self.assertFalse(mm.annotations("0,2,3,squats", acc, 100)[0].complete)
        for invalid in ["1,2,2,bench_press", "1,2,0,squats", "1,2,3,squats\n2,3,4,squats"]:
            with self.assertRaises(ValueError):
                mm.annotations(invalid, acc, 100)

    def test_no_gap_interpolation_or_clock_reversal(self):
        times = np.r_[np.arange(0, 5000, 10), np.arange(5500, 11000, 10)]
        x = np.column_stack((times // 33, times, np.ones((len(times), 3))))
        self.assertEqual(mm.check_stream(x, 5)["gaps_over_limit"], 1)
        grid, valid = mm.summarize(x, 0, 110)
        self.assertTrue(np.isnan(grid[49:56]).all())
        self.assertTrue(all(t >= 56 for t in mm.starts_for(valid)))
        x[10, 1] = 10
        with self.assertRaises(ValueError):
            mm.check_stream(x, 5)

    def test_mixed_windows_are_explicit(self):
        starts = np.array([0, 25, 50, 75, 100])
        sets = [mm.Set(50, 100, "lunges", 3)]
        self.assertEqual(mm.pure_labels(starts, sets).tolist(),
                         [mm.OUTSIDE, None, "lunges", None, mm.OUTSIDE])
        self.assertEqual(mm.centre_labels(starts, sets).tolist(),
                         [mm.OUTSIDE, "lunges", "lunges", mm.OUTSIDE, mm.OUTSIDE])

    def test_segment_breaks_on_gap_or_unknown(self):
        starts = np.arange(25) * 5
        choices = ["squats"] * 12 + [None] + ["squats"] * 12
        self.assertEqual(len(mm.segments(starts, choices)), 2)
        ix = np.delete(starts, 12)
        classes = np.array([mm.OUTSIDE, "squats"])
        self.assertEqual(len(mm.dense_segments(ix, np.tile([.1, .9], (24, 1)), classes)), 2)
        self.assertEqual(mm.dense_segments(ix, np.tile([.49, .51], (24, 1)), classes), [])

    def test_no_overlapping_or_gap_crossing_extensions(self):
        seq = [mm.Set(20, 95, "squats"), mm.Set(100, 170, "pushups")]
        valid = np.ones(200, dtype=bool)
        extended = mm.extend(seq, valid, 10)
        self.assertEqual(extended[0].end, extended[1].start)
        valid[15] = False
        self.assertEqual(mm.extend(seq, valid, 10)[0], seq[0])

    def test_one_to_one_ignores_names_and_counts(self):
        truth = [mm.Set(0, 100, "squats", 7)]
        pred = [mm.Set(0, 100, "pushups"), mm.Set(0, 60, "squats")]
        self.assertEqual(mm.matches(truth, pred), {0: 0})
        self.assertEqual(mm.matches(truth, [mm.Set(0, 49, "squats")]), {})

    def test_unmatched_and_incomplete_sets_remain_in_denominator(self):
        truth = [mm.Set(0, 100, "squats", 8, False), mm.Set(130, 220, "squats", 10, False)]
        r = mm.Session(8, None, np.ones(400, dtype=bool), truth, {})
        pred = [mm.Set(0, 100, "squats"), mm.Set(250, 320, "lunges")]
        out, _ = mm.score(r, pred, {}, {"squats": 10})
        self.assertEqual([out[k] for k in ("sets", "named", "countable", "wholly_outside")],
                         [2, 1, 0, 1])

    def test_accelerometer_features_isolated(self):
        grid = np.random.default_rng(1).normal(size=(100, 6))
        starts = np.array([0, 50])
        a = mm.descriptors(grid, starts)
        counts = mm.count_options(grid)
        grid[:, 3:] = 0
        self.assertTrue(np.isfinite(a).all())
        np.testing.assert_array_equal(a[:, :4], mm.descriptors(grid, starts)[:, :4])
        np.testing.assert_array_equal(counts[:8], mm.count_options(grid)[:8])

    def test_weights_do_not_reward_more_visits(self):
        w = mm.weights(["a", "a", "a", "b"], [0, 0, 1, 1])
        np.testing.assert_allclose(w, [.25, .25, .5, 1])

    def test_nonmedian_control_scores_only_named_sets(self):
        truth = [mm.Set(0, 100, "squats", 7), mm.Set(150, 250, "pushups", 8)]
        r = mm.Session(7, np.zeros((250, 6)), np.ones(250, dtype=bool), truth, {})
        pred = [mm.Set(0, 100, "squats"), mm.Set(150, 250, "squats")]
        with patch.object(mm, "count_options", return_value=[7]):
            out, _ = mm.score(r, pred, {"squats": 0, "pushups": 0},
                              {"squats": 10, "pushups": 10})
        self.assertEqual([out[k] for k in ("nonmedian_sets", "nonmedian_exact", "wrong_name",
                                           "joint_exact", "joint_median_exact")], [2, 1, 1, 1, 0])

    def test_variable_cycle_counts_and_flat_signal(self):
        x = np.zeros((140, 6))
        self.assertTrue(np.all(mm.count_options(x) == 0))
        x[:, 0] = np.sin(2 * np.pi * np.arange(len(x)) / 20)
        self.assertEqual(mm.count_options(x)[0], 7)
