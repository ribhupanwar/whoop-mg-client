import math
import unittest

from tools.research.hybrid_session import STATIONS, review


def phase(start, end, label, **kwargs):
    return dict(start=start, end=end, label=label, **kwargs)


class HybridSessionTests(unittest.TestCase):
    def test_eight_stations_intervals_and_gaps_are_owner_markers(self):
        phases = []
        for i, station in enumerate(STATIONS):
            t = i * 500
            phases.extend([phase(t, t + 300, "run", meters=1000),
                           phase(t + 300, t + 330, "transition"),
                           phase(t + 330, t + 430, station),
                           phase(t + 430, t + 480, "rest")])
        out = review(dict(start=0, end=4000, phases=phases))
        self.assertEqual(out["unmarked_seconds"], 160)
        self.assertEqual(out["owner_seconds"]["run"], 2400)
        self.assertEqual(out["owner_seconds"]["transition"], 240)
        self.assertEqual(out["owner_seconds"]["rest"], 400)
        self.assertEqual(out["phases"][0]["run_seconds_per_km"], 300)
        self.assertEqual(out["titan_segments"], [])
        for p in out["phases"]:
            self.assertIsNone(p["mean_bpm"])
            self.assertIsNone(p["zone_seconds_0_to_5"])
            self.assertIsNone(p["shadow_reps"])
            self.assertIsNone(p["matching_sport_seconds"])

    def test_one_vote_per_second_and_karvonen_edges(self):
        samples = [dict(unix=i, bpm=hr, qualified=True)
                   for i, hr in enumerate([99, 100, 120, 130, 140, 150, 160, 161, 170])]
        samples += [samples[0], dict(unix=8, bpm=171, qualified=True), samples[8],
                    dict(unix=9, bpm=155, qualified=False)]
        data = dict(start=0, end=12, phases=[phase(0, 10, "rowing"), phase(10, 12, "unknown")],
                    anchors=dict(resting=60, maximum=160), hr=samples)
        row, empty = review(data)["phases"]
        self.assertEqual(row["zone_seconds_0_to_5"], [1, 1, 1, 1, 1, 2])
        self.assertEqual(row["above_max_seconds"], 1)
        self.assertEqual(row["hr_seconds"], 8)
        self.assertEqual(row["disputed_seconds"], 1)
        self.assertEqual(row["missing_hr_seconds"], 2)
        self.assertIsNone(empty["mean_bpm"])
        self.assertEqual(row, review(dict(data, hr=samples[::-1]))["phases"][0])

    def test_titan_replay_without_marker_feedback(self):
        data = dict(start=1, end=101, phases=[phase(1, 81, "run"), phase(81, 101, "sled_push")],
                    windows=[dict(start=1, end=101, active=True, confidence=.9, sport="running")])
        result = review(data)
        first, second = result["phases"]
        self.assertEqual(first["matching_sport_seconds"], 80)
        self.assertEqual(second["titan_seconds"], {"running": 20})
        self.assertIsNone(second["matching_sport_seconds"])
        self.assertEqual(result["titan_segments"][0]["confirmation_seconds"], 100)
        self.assertEqual(result["titan_segments"], review(dict(data, phases=[]))["titan_segments"])

    def test_gym_sets_keep_observed_reps_and_reject_gaps(self):
        samples = [[i * 20, 4 * math.sin(2 * math.pi * i / 100), 0, 9.81] for i in range(1000)]
        def check(rows):
            p = phase(0, 20, "gym_set", reps=10, motion=dict(hz=50, samples=rows))
            result = review(dict(start=0, end=20, phases=[p]))["phases"][0]
            self.assertEqual(result["owner_reps"], 10)
            return result["shadow_reps"]
        self.assertIsNone(check(samples[1:]))
        self.assertIsNone(check([samples[0]] + samples[:-1]))
        self.assertIsNone(check([[t, 0, 0, 9.81] for t, *_ in samples]))
        self.assertIsNotNone(check(samples))

    def test_bad_boundaries_or_anchors_fail_closed(self):
        for phases in [[phase(0, 60, "run"), phase(59, 65, "rest")],
                       [phase(0, 90, "gym_set", reps=-1)], [phase(0, 110, "rowing")],
                       [phase(10, 10, "rest")], [phase(0, 60, "unrecognized")]]:
            with self.assertRaises(ValueError):
                review(dict(start=0, end=100, phases=phases))
        with self.assertRaises(ValueError):
            review(dict(start=0, end=100, phases=[], anchors=dict(resting=60, maximum=60)))
