"""Executable unittest fixtures for the sleep maximum-accuracy audit.

No pytest dependency: protocol CI uses unittest discovery. Policy hypotheses
are characterized rather than hidden by expected-failure markers.
Synthetic data only; no real-night accuracy claim.
"""
import math
import unittest
from datetime import datetime, timedelta, timezone

from whoop.health import (
    HR_DROP_BPM, HR_SLEEP_BASELINE_MULT, QUIESCENT_HR_SLEEP_MULT,
    SleepPeriod, sleep_debt, detect_sleep,
)
from whoop.records import RecordHeader, V18Sample
from whoop.sleep_analysis import analyze_sleep, sleep_consistency
from whoop.sleep_stage import (
    BASE_LOG_PRIOR, DEEP_GATE_SLOPE, DEEP_GATE_THRESHOLD, STAGE_NAMES, TRANSITION,
    _base_emissions, _cycle_prior, _features, _percentile_rank, stage_sleep,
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

    def test_f06_quiet_fraction_denominator_observed_rows_vs_elapsed_seconds(self):
        # F-06: verify_sleep_periods / merge_sleep_periods computes quiet_fraction
        # over observed rows rather than elapsed period duration, inflating quiet
        # fraction when telemetry contains sparse gaps inside the sleep span.
        offset = timedelta(hours=5, minutes=30)
        start = int(datetime(2026, 11, 20, 22, tzinfo=timezone(offset)).timestamp())
        end = start + 8 * 3600

        def mk(u, hr, motion, state):
            return V18Sample(
                RecordHeader(18, 0x80, u - start + 1000, u, 0),
                hr, dynamic_accel_g=motion, gravity_g=(0.0, 0.0, 1.0), sleep_state=state,
            )

        samples = [mk(u, 86, 0.28, 0) for u in range(start - 900, start)]
        # Alternating 20s observed quiet, 10s dropped inside an 8h window (~66.7% density).
        observed_sleep_rows = 0
        for u in range(start, end):
            if (u - start) % 30 < 20:
                samples.append(mk(u, 54, 0.008, 2))
                observed_sleep_rows += 1
        samples.extend(mk(u, 84, 0.24, 3) for u in range(end, end + 900))

        periods = detect_sleep(samples, tz_offset=offset)
        self.assertGreaterEqual(len(periods), 1)
        p = max(periods, key=lambda item: item.duration_s)
        self.assertGreaterEqual(p.duration_s, 7 * 3600)
        in_window = [s for s in samples if p.start_unix <= s.unix <= p.end_unix]
        elapsed_quiet = sum(1 for s in in_window if s.dynamic_accel_g <= 0.04) / max(1, p.duration_s)
        self.assertAlmostEqual(p.quiet_fraction, 1.0, places=3)
        self.assertLess(elapsed_quiet, 0.72)
        self.assertGreater(p.quiet_fraction - elapsed_quiet, 0.25)

    def test_f04_efficiency_proxy_ignores_staging_wake_within_quiet_period(self):
        # F-04: analyze_sleep derives efficiency_pct purely from SleepPeriod.quiet_fraction,
        # ignoring stage_sleep wake epochs triggered by jerk/HR bouts inside the period.
        p = SleepPeriod(start_unix=BASE, end_unix=BASE + 8 * 3600 - 1,
                        quiet_fraction=0.95, mean_hr=56.0, wake_events=1)
        rows = []
        for i in range(8 * 3600):
            # Subtle 5s-stepped background gravity jitter + a 30-min mid-night elevated HR + jerk wake bout
            in_wake_bout = 3600 <= i < 5400
            gz = (1.0 if i % 2 == 0 else 0.0) if in_wake_bout else (1.0 if i % 10 == 0 else 0.999)
            gx = (1.0 if i % 2 == 1 else 0.0) if in_wake_bout else (0.044 if i % 10 == 0 else 0.0)
            rows.append(V18Sample(
                RecordHeader(18, 0x80, i, BASE + i, 0),
                heart_rate=90 if in_wake_bout else 54,
                rr_intervals_ms=[],
                dynamic_accel_g=0.08 if in_wake_bout else 0.005,
                gravity_g=(gx, 0.0, gz),
                sleep_state=0 if in_wake_bout else 2,
            ))
        report = analyze_sleep(rows, [p], 8.0, [], None)
        staging = stage_sleep(rows, p)
        self.assertEqual(report.efficiency_pct, 95.0)
        self.assertGreater(staging.wake_min, 10.0)

    def test_f09_base_log_prior_compounds_markov_transition_prior_every_epoch(self):
        # F-09: _base_emissions adds stationary BASE_LOG_PRIOR per 30s epoch on top of
        # TRANSITION matrix transition log-probabilities and _cycle_prior.
        span = 2 * 3600
        sec_hr = {BASE + i: 55.0 for i in range(span)}
        sec_gravity = {BASE + i: (0.0, 0.0, 1.0) for i in range(span)}
        epochs = _features(BASE, BASE + span, sec_hr, sec_gravity, {})
        emissions = _base_emissions(epochs)
        self.assertGreater(len(emissions), 200)
        self.assertAlmostEqual(
            emissions[0]["light"] - emissions[0]["awake"],
            BASE_LOG_PRIOR["light"] - BASE_LOG_PRIOR["awake"],
            places=6,
        )
        self.assertGreater(BASE_LOG_PRIOR["light"], BASE_LOG_PRIOR["deep"])
        self.assertGreater(BASE_LOG_PRIOR["light"], BASE_LOG_PRIOR["rem"])
        prior0 = _cycle_prior(epochs[0].clock, math.inf)
        self.assertGreater(prior0["deep"], 0.0)
        for source in STAGE_NAMES:
            self.assertAlmostEqual(sum(TRANSITION[source].values()), 1.0, places=9)
