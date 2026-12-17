"""Executable unittest fixtures for the sleep maximum-accuracy audit.

No pytest dependency: protocol CI uses unittest discovery. Policy hypotheses
are characterized rather than hidden by expected-failure markers.
Synthetic data only; no real-night accuracy claim.
"""
import unittest
from datetime import datetime, timedelta, timezone

from whoop.health import (
    HR_DROP_BPM, HR_SLEEP_BASELINE_MULT, QUIESCENT_HR_SLEEP_MULT,
    SleepPeriod, sleep_debt, detect_sleep,
)
from whoop.records import RecordHeader, V18Sample
from whoop.sleep_analysis import analyze_sleep, sleep_consistency
from whoop.sleep_stage import (
    DEEP_GATE_SLOPE, DEEP_GATE_THRESHOLD, STAGE_NAMES, TRANSITION,
    _percentile_rank,
)

BASE = 1_700_000_000


def _night(day, bed_utc_hour, duration_h=8):
    start = BASE + day * 86400 + round(bed_utc_hour * 3600)
    return start, start + round(duration_h * 3600) - 1


def _period(hours, quiet=0.9):
    return SleepPeriod(start_unix=BASE,
                       end_unix=BASE + round(hours * 3600) - 1,
                       quiet_fraction=quiet, mean_hr=55.0, wake_events=0)


class SleepMaximumAccuracyAuditTests(unittest.TestCase):
    def test_transition_rows_are_probability_distributions(self):
        for source in STAGE_NAMES:
            with self.subTest(source=source):
                row = TRANSITION[source]
                self.assertAlmostEqual(sum(row.values()), 1.0, places=9)
                self.assertTrue(all(value >= 0 for value in row.values()))

    def test_awake_transition_penalties(self):
        self.assertEqual(TRANSITION["awake"]["deep"], 0.0)
        self.assertEqual(TRANSITION["awake"]["rem"], 0.0)

    def test_sleep_debt(self):
        self.assertAlmostEqual(sleep_debt([6., 6., 6.], 8.), 6.)
        self.assertAlmostEqual(sleep_debt([10., 6.], 8.), 2.)

    def test_current_utc_consistency_without_timezone_provenance(self):
        # This API receives no per-night timezones; do not pretend it knows
        # local times. A future timezone-aware API needs new inputs.
        before = [_night(d, 4.) for d in range(7)]
        after = [_night(d + 7, 15.) for d in range(7)]
        pct, used = sleep_consistency(before + after)
        self.assertEqual(used, 14)
        self.assertEqual(pct, 50.0)

    def test_current_composite_component_availability(self):
        periods = [_period(7.)]
        without = analyze_sleep([], periods, 8., [], None)
        with_history = analyze_sleep([], periods, 8.,
                                     [_night(d, 4.) for d in range(3)], None)
        self.assertGreater(with_history.performance_pct, without.performance_pct)

    def test_current_strict_hr_confirmation(self):
        for active in range(30, 221):
            primary = active - HR_DROP_BPM
            for mult in (HR_SLEEP_BASELINE_MULT, QUIESCENT_HR_SLEEP_MULT):
                self.assertEqual(min(primary, active * mult), primary)

    def test_current_quiet_fraction_efficiency_proxy(self):
        report = analyze_sleep([], [_period(7., 1.)], 8., [], None)
        self.assertEqual(report.efficiency_pct, 100.)

    def test_current_missing_flatness_penalty(self):
        rank = _percentile_rank([0.1, 0.2, 0.3, 0.4], None)
        self.assertEqual(rank, 0.5)
        self.assertAlmostEqual(DEEP_GATE_SLOPE * max(0., rank - DEEP_GATE_THRESHOLD),
                               1.25)

    def test_genuine_thirteen_hour_candidate_not_dropped_at_legacy_ceiling(self):
        # Mirrors existing Swift long-night regression. Active baseline before
        # and after a dense, worn, low-HR band-sleep-confirmed interval.
        offset = timedelta(hours=5, minutes=30)
        start = int(datetime(2026, 11, 18, 22, tzinfo=timezone(offset)).timestamp())
        end = start + 13 * 3600
        def rows(lo, hi, hr, motion, state):
            return [V18Sample(RecordHeader(18, 0x80, u, u, 0), hr,
                              dynamic_accel_g=motion, gravity_g=(0, 0, 1),
                              sleep_state=state) for u in range(lo, hi)]
        samples = (rows(start - 600, start, 85, 0.3, 0)
                   + rows(start, end, 55, 0.008, 2)
                   + rows(end, end + 600, 83, 0.22, 3))
        traces = []
        periods = detect_sleep(samples, tz_offset=offset, trace_sink=traces.append)
        self.assertFalse(any(t.get("gate") == "minSleepMin" and
                             t.get("duration", 0) >= 13 * 3600 and
                             t.get("verdict") == "dropped" for t in traces))
        self.assertTrue(any(p.duration_s > 12 * 3600 for p in periods),
                        "Genuine long night must survive the actual detector")
