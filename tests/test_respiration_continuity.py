"""Beat-segment continuity regressions (Python port of Respiration.beatSegments).

These pin the SAME scenarios as ios/StrapTests/RespirationBeatSegmentReliabilityTests.swift
so the logic is exercised on every CI runner. They do not replace the native XCTest suite.
"""
import csv
import json
import math
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

TOOLS_DIR = Path(__file__).resolve().parents[1] / "tools"
sys.path.insert(0, str(TOOLS_DIR))

import respiration_continuity as rc  # noqa: E402
from respiration_continuity import S  # noqa: E402


def counts(segments):
    return [len(s) for s in segments]


def empties(seconds):
    return [S(t, []) for t in seconds]


class SegmentContinuity(unittest.TestCase):
    def test_natural_empty_second_stays_continuous(self):
        rows = [S(0, [1200]), S(1, []), S(2, [1200])]
        self.assertEqual(counts(rc.segments_new(rows)), [2])

    def test_gap_tolerance_boundary_with_valid_intervals(self):
        at = [S(0, [1000])] + empties(range(1, 4)) + [S(4, [1000])]
        over = [S(0, [1000])] + empties(range(1, 5)) + [S(5, [1000])]
        short = [S(0, [800])] + empties(range(1, 4)) + [S(4, [800])]
        self.assertEqual(counts(rc.segments_new(at)), [2])      # gap 3.0 is not > 3.0
        self.assertEqual(counts(rc.segments_new(over)), [1, 1])  # gap 4.0
        self.assertEqual(counts(rc.segments_new(short)), [1, 1])  # gap 3.2

    def test_ten_and_twenty_present_empty_records_break(self):
        for n in (10, 20):
            rows = [S(0, [1200])] + empties(range(1, n + 1)) + [S(n + 1, [1200])]
            self.assertEqual(counts(rc.segments_new(rows)), [1, 1], n)
            # Baseline 93b3f7d concealed the interruption (the confirmed P0).
            self.assertEqual(counts(rc.segments_old(rows)), [2], n)

    def test_early_surplus_cannot_mask_late_dropout(self):
        rows = [S(i, [600, 600]) for i in range(60)] + empties(range(60, 68)) + [S(68, [600, 600])]
        self.assertEqual(counts(rc.segments_new(rows)), [120, 2])
        self.assertEqual(counts(rc.segments_old(rows)), [122])

    def test_absent_records_break(self):
        rows = [S(i, [800]) for i in range(6)] + [S(16, [800])]
        self.assertEqual(counts(rc.segments_new(rows)), [6, 1])

    def test_invalid_only_is_boundary_and_mixed_keeps_valid(self):
        self.assertEqual(counts(rc.segments_new([S(0, [1200]), S(1, [100, 65535]), S(2, [1200])])), [1, 1])
        self.assertEqual(counts(rc.segments_new([S(0, [1200]), S(1, [1200, 100]), S(2, [1200])])), [3])

    def test_hard_boundaries(self):
        base = lambda mid: [S(0, [1200]), mid, S(2, [1200])]  # noqa: E731
        for mid in (S(1, [1200], hr=0), S(1, [], hr=0), S(1, [1200], motion=None),
                    S(1, [], motion=0.5), S(1, [1200], motion=0.1001),
                    S(1, [1200], motion=0.001, temp=22.0)):
            self.assertEqual(counts(rc.segments_new(base(mid))), [1, 1])
        self.assertEqual(counts(rc.segments_new(base(S(1, [1200], motion=0.10)))), [3])

    def test_order_duplicates_and_clock_jumps(self):
        self.assertEqual(counts(rc.segments_new([S(2, [1200]), S(0, [1200]), S(1, [1200])])), [3])
        self.assertEqual(counts(rc.segments_new([S(0, [1200]), S(0, [1200]), S(1, [1200])])), [2])
        self.assertEqual(counts(rc.segments_new([S(0, [1200]), S(1, [1200]), S(3600, [1200])])), [2, 1])
        rows = [S(1000 + i, [1200]) for i in range(5)] + [S(i, [1200]) for i in range(5)]
        self.assertEqual(counts(rc.segments_new(rows)), [5, 5])

    def test_low_heart_rate_fixture_stays_one_segment(self):
        rows = rc.gen(300, 1500, 0, 15)
        self.assertTrue(any(not r.rr for r in rows))
        segments = rc.segments_new(rows)
        self.assertEqual(counts(segments), [sum(len(r.rr) for r in rows)])

    def test_pr543_regression_higher_hr_empty_rr_breaks_to_preserve_consensus(self):
        # Single empty RR second at HR > 60 bpm breaks under guarded segments_new,
        # whereas unguarded PR #543 bridged it; <= 60 bpm stays continuous.
        for hi_hr in (61, 75, 85, 110):
            rows = [S(0, [800], hr=hi_hr), S(1, [], hr=hi_hr), S(2, [800], hr=hi_hr)]
            self.assertEqual(counts(rc.segments_pr543_unconditional(rows)), [2], hi_hr)
            self.assertEqual(counts(rc.segments_new(rows)), [1, 1], hi_hr)
        for lo_hr in (50, 60):
            rows = [S(0, [1150], hr=lo_hr), S(1, [], hr=lo_hr), S(2, [1150], hr=lo_hr)]
            self.assertEqual(counts(rc.segments_new(rows)), [2], lo_hr)

        # Mixed-HR night reproduction: valid 55 bpm sleeping stretch (19 bpm RSA, 2 windows)
        # followed by elevated-HR 78 bpm quiet arousal/drift with periodic empty-RR voids
        # (avg ~0.90s/s coverage >= 0.80 so bridged segment enters consensus denominator).
        # Unguarded PR #543 bridges those voids into 3 discordant ~10 bpm windows (2/5 < 50% -> None);
        # <= 60 bpm guard breaks on the empty seconds and preserves 19.0 bpm.
        sleeping = rc.gen(660, 1091, 65, 19)
        elevated = []
        for i in range(900):
            drift = int(round(40 * math.sin(2 * math.pi * (4.0 / 60.0) * i)))
            m = i % 5
            if m == 4:
                rr_vals = []
            elif m in (0, 2):
                rr_vals = [750 + drift, 750 + drift]
            else:
                rr_vals = [750 + drift]
            elevated.append(S(700 + i, rr_vals, hr=80))
        mixed = sleeping + elevated
        unguarded = rc.estimate(mixed, rc.segments_pr543_unconditional)
        guarded = rc.estimate(mixed, rc.segments_new)
        self.assertIsNone(unguarded["rpm"], f"PR #543 unconditional bridging should fail consensus, got {unguarded}")
        self.assertIn("Insufficient RSA consensus", unguarded["reason"])
        self.assertIsNotNone(guarded["rpm"], guarded["reason"])
        self.assertAlmostEqual(guarded["rpm"], 19.0, delta=1.0)


class Estimator(unittest.TestCase):
    def test_positive_fixtures_publish_accurate_estimates(self):
        for mean_rr in (1500, 1200, 800):
            for bpm in (12, 15, 18):
                est = rc.estimate(rc.gen(900, mean_rr, 60, bpm))
                self.assertIsNotNone(est["rpm"], (mean_rr, bpm, est["reason"]))
                self.assertAlmostEqual(est["rpm"], bpm, delta=1.0)

    def test_ten_minute_fifty_bpm_fixture(self):
        est = rc.estimate(rc.gen(600, 1200, 60, 15))
        self.assertEqual((est["rpm"], est["beats"], est["windows"]), (15.0, 500, 2))

    def test_rejections_remain(self):
        self.assertIsNone(rc.estimate(rc.gen(600, 1200, 0, 15))["rpm"])
        self.assertIsNone(rc.estimate(rc.gen(20, 1000, 60, 15))["rpm"])
        half = rc.gen(140, 1200, 60, 15)
        rows = half + empties(range(140, 160)) + [S(160 + i, s.rr, hr=50) for i, s in enumerate(half)]
        self.assertEqual(len(rc.segments_new(rows)), 2)
        self.assertIsNone(rc.estimate(rows)["rpm"])


class ReplayCli(unittest.TestCase):
    def test_csv_replay_reports_baseline_and_candidate(self):
        rows = [S(0, [1200])] + empties(range(1, 11)) + [S(11, [1200])]
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "export.csv"
            with path.open("w", newline="") as handle:
                writer = csv.writer(handle)
                writer.writerow(["unix", "heart_rate_bpm", "rr_ms", "dynamic_accel_g", "skin_temp_c"])
                for r in rows:
                    writer.writerow([1_800_000_000 + r.unix, 60, "|".join(map(str, r.rr)), 0.01, 33.0])
            out = subprocess.run([sys.executable, str(TOOLS_DIR / "respiration_continuity.py"), str(path)],
                                 capture_output=True, text=True, check=True).stdout
        report = json.loads(out)
        self.assertFalse(report["native"])
        self.assertEqual(report["empty_rr_records"], 10)
        self.assertEqual(report["baseline_93b3f7d"]["segments"], 1)
        self.assertEqual(report["candidate"]["segments"], 2)


if __name__ == "__main__":
    unittest.main()
