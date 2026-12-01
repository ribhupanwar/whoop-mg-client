"""Deterministic tests for the read-only Recovery Parity Lab.

These tests never modify production HRV, RHR, RR filtering, Recovery or step
logic. They assert that the lab (a) reproduces production Recovery unchanged,
(b) exposes the baseline-window sensitivity that ``Baseline.from_daily``
currently ignores, (c) surfaces RR quality without gating production, and
(d) reports honesty (no fabricated reference, missing stays missing).
"""

import math
import unittest

from whoop.accuracy.recovery_parity import (
    BASELINE_HORIZONS,
    HRV_WINDOW_CANDIDATES,
    LAB_VERSION,
    analyze_night,
    attribute_recovery_error,
    build_report,
    investigate_baseline_window,
    overnight_weighted_candidate,
)
from whoop.health import (
    MIN_BASELINE_DAYS,
    ROLLING_BASELINE_DAYS,
    Baseline,
    recovery_score,
)
from whoop.hrv_research import SamplePoint
from whoop.records import RecordHeader, V18Sample
from whoop.research_overnight_weighting import NightEpoch


def _v18(unix: int, hr: int, accel: float = 0.0, rr: tuple[int, ...] = ()) -> V18Sample:
    return V18Sample(
        header=RecordHeader(
            version=18, flags=0x80, record_index=unix, unix=unix, subsec_q15=0
        ),
        heart_rate=hr,
        rr_intervals_ms=list(rr),
        dynamic_accel_g=accel,
    )


def _baseline(days: int, ln_mean: float = 4.0, rhr_mean: float = 58.0) -> Baseline:
    return Baseline(
        ln_rmssd_mean=ln_mean,
        ln_rmssd_sd=0.15,
        rhr_mean=rhr_mean,
        rhr_sd=3.0,
        days=days,
    )


def _history(n: int, ln: float = 4.0, rhr: float = 58.0) -> tuple[list[float], list[float]]:
    return [ln] * n, [rhr] * n


def _make_run(start_unix: int, duration_s: int, rr_pair: tuple[float, float], stage: str = "deep") -> list[SamplePoint]:
    return [
        SamplePoint(
            unix=start_unix + i,
            heart_rate=66,
            rr_ms=(rr_pair[i % 2],),
            dynamic_accel_g=0.01,
            wearing=True,
            stage=stage,
        )
        for i in range(duration_s)
    ]


class LabIdentityTests(unittest.TestCase):
    def test_version_and_horizons(self):
        self.assertTrue(LAB_VERSION.startswith("2026.12.01"))
        self.assertEqual(BASELINE_HORIZONS, ("all", str(ROLLING_BASELINE_DAYS), "7"))
        self.assertEqual(ROLLING_BASELINE_DAYS, 28)
        self.assertEqual(MIN_BASELINE_DAYS, 7)

    def test_hrv_window_candidates_are_shadow_names(self):
        self.assertIn("1_production_longest_deep", HRV_WINDOW_CANDIDATES)
        self.assertIn("5_pooled_sws_rmssd", HRV_WINDOW_CANDIDATES)
        # The lab must not invent new production HRV windows.
        self.assertEqual(len(HRV_WINDOW_CANDIDATES), 4)


class ProductionParityTests(unittest.TestCase):
    """The lab's headline production result must equal a direct call."""

    def test_headline_matches_direct_recovery_score(self):
        base = _baseline(14)
        row = analyze_night(
            date_key="2026-11-24",
            ln_rmssd=4.1,
            rhr=56.0,
            sleep_hours=7.5,
            sleep_need_hours=8.0,
            baseline=base,
        )
        direct = recovery_score(
            ln_rmssd=4.1,
            rhr=56.0,
            sleep_hours=7.5,
            sleep_need_hours=8.0,
            baseline=base,
        )
        self.assertEqual(row.production.score, direct.score)
        self.assertEqual(row.production.hrv_component, direct.hrv_component)
        self.assertEqual(row.production.rhr_component, direct.rhr_component)
        self.assertEqual(row.production.sleep_component, direct.sleep_component)

    def test_missing_baseline_yields_no_score(self):
        row = analyze_night(
            date_key="2026-11-24",
            ln_rmssd=4.1,
            rhr=56.0,
            history_ln_rmssd=[4.0, 4.1],
            history_rhr=[58.0, 57.0],
        )
        self.assertIsNone(row.production.score)
        self.assertEqual(row.production.level.name, "CALIBRATING")

    def test_respiratory_damping_preserved(self):
        base = _baseline(14)
        row = analyze_night(
            date_key="2026-11-24",
            ln_rmssd=4.1,
            rhr=56.0,
            sleep_hours=7.5,
            sleep_need_hours=8.0,
            baseline=base,
            respiratory_rate=16.0,
            respiratory_rate_baseline=14.0,
        )
        direct = recovery_score(
            ln_rmssd=4.1,
            rhr=56.0,
            sleep_hours=7.5,
            sleep_need_hours=8.0,
            baseline=base,
            respiratory_rate=16.0,
            respiratory_rate_baseline=14.0,
        )
        self.assertEqual(row.production.score, direct.score)


class BaselineWindowTests(unittest.TestCase):
    """Expose that from_daily ignores the 28/7-day windows (evidence finding)."""

    def test_all_history_matches_from_daily(self):
        ln = [4.0 + 0.01 * i for i in range(40)]
        rhr = [60.0 - 0.02 * i for i in range(40)]
        base = Baseline.from_daily(ln, rhr)
        row = analyze_night(
            date_key="d",
            ln_rmssd=ln[-1],
            rhr=rhr[-1],
            history_ln_rmssd=ln,
            history_rhr=rhr,
        )
        all_row = next(s for s in row.baseline_sensitivity if s.horizon == "all")
        self.assertEqual(all_row.days_used, 40)  # no cap applied
        self.assertAlmostEqual(all_row.ln_rmssd_mean, round(base.ln_rmssd_mean, 6), places=6)

    def test_horizons_differ_when_history_exceeds_window(self):
        ln = [4.0 + 0.01 * i for i in range(40)]
        rhr = [60.0 - 0.02 * i for i in range(40)]
        row = analyze_night(
            date_key="d",
            ln_rmssd=ln[-1],
            rhr=rhr[-1],
            history_ln_rmssd=ln,
            history_rhr=rhr,
        )
        by_h = {s.horizon: s for s in row.baseline_sensitivity}
        self.assertEqual(by_h["all"].days_used, 40)
        self.assertEqual(by_h["28"].days_used, 28)
        self.assertEqual(by_h["7"].days_used, 7)
        # A rising ln series means the shorter window has the higher mean.
        self.assertGreater(by_h["7"].ln_rmssd_mean, by_h["28"].ln_rmssd_mean)
        self.assertGreater(by_h["28"].ln_rmssd_mean, by_h["all"].ln_rmssd_mean)

    def test_short_history_all_horizons_equal(self):
        ln, rhr = _history(5, 4.0, 58.0)
        row = analyze_night(
            date_key="d", ln_rmssd=4.0, rhr=58.0, history_ln_rmssd=ln, history_rhr=rhr
        )
        scores = {s.horizon: s.score for s in row.baseline_sensitivity}
        # Fewer than MIN_BASELINE_DAYS -> every horizon abstains.
        self.assertTrue(all(v is None for v in scores.values()))


class RrQualityTests(unittest.TestCase):
    def test_rr_quality_none_without_samples(self):
        row = analyze_night(date_key="d", ln_rmssd=4.0, rhr=58.0, baseline=_baseline(14))
        self.assertIsNone(row.rr_quality)

    def test_rr_quality_counts_from_samples(self):
        # 60 s of clean contiguous beats at 1 Hz, one RR each.
        samples = [_v18(1_000 + i, hr=60, accel=0.01, rr=(1000,)) for i in range(60)]
        row = analyze_night(
            date_key="d",
            ln_rmssd=4.0,
            rhr=58.0,
            baseline=_baseline(14),
            samples=samples,
        )
        self.assertIsNotNone(row.rr_quality)
        self.assertEqual(row.rr_quality.raw_rr_count, 60)
        self.assertGreaterEqual(row.rr_quality.accepted_nn_count, 0)
        self.assertEqual(
            row.rr_quality.rejected_beats,
            row.rr_quality.raw_rr_count - row.rr_quality.accepted_nn_count,
        )


class HrvWindowTests(unittest.TestCase):
    def test_windows_missing_without_session(self):
        row = analyze_night(date_key="d", ln_rmssd=4.0, rhr=58.0, baseline=_baseline(14))
        self.assertEqual(len(row.hrv_windows), len(HRV_WINDOW_CANDIDATES))
        self.assertTrue(all(w.rmssd_ms is None for w in row.hrv_windows))

    def test_windows_populated_from_session(self):
        run = _make_run(10_000, 1400, (840.0, 880.0), stage="deep")
        row = analyze_night(
            date_key="d",
            ln_rmssd=4.0,
            rhr=58.0,
            baseline=_baseline(14),
            sample_points=run,
            session_start=9_000,
            session_end=12_000,
        )
        by_name = {w.name: w for w in row.hrv_windows}
        prod = by_name["1_production_longest_deep"]
        self.assertIsNotNone(prod.rmssd_ms)
        self.assertGreater(prod.rmssd_ms, 0.0)
        self.assertAlmostEqual(prod.ln_rmssd, round(math.log(prod.rmssd_ms), 6), places=5)


class ReferenceHonestyTests(unittest.TestCase):
    def test_no_reference_not_established(self):
        row = analyze_night(date_key="d", ln_rmssd=4.1, rhr=56.0, baseline=_baseline(14))
        report = build_report([row])
        self.assertFalse(report.accuracy_established)
        self.assertEqual(report.reference_nights, 0)
        self.assertIn("cannot be established", report.note)
        self.assertIsNone(row.recovery_error)

    def test_reference_error_and_stats(self):
        base = _baseline(14)
        rows = [
            analyze_night(
                date_key=f"d{i}",
                ln_rmssd=4.1,
                rhr=56.0,
                sleep_hours=7.5,
                sleep_need_hours=8.0,
                baseline=base,
                reference_recovery=60.0 + i,
            )
            for i in range(5)
        ]
        report = build_report(rows)
        self.assertTrue(report.accuracy_established)
        self.assertEqual(report.aligned_nights, 5)
        self.assertEqual(report.coverage_pct, 100.0)
        self.assertIsNotNone(report.stats)
        # Signed error is production - reference.
        for r in rows:
            self.assertAlmostEqual(
                r.recovery_error, r.production.score - r.reference_recovery, places=6
            )

    def test_mixed_coverage(self):
        base = _baseline(14)
        rows = [
            analyze_night(
                date_key="a", ln_rmssd=4.1, rhr=56.0, baseline=base, reference_recovery=61.0
            ),
            analyze_night(date_key="b", ln_rmssd=4.1, rhr=56.0, baseline=base),
        ]
        report = build_report(rows)
        self.assertEqual(report.reference_nights, 1)
        self.assertEqual(report.aligned_nights, 1)
        self.assertEqual(report.coverage_pct, 50.0)


class BaselineInvestigationTests(unittest.TestCase):
    def test_unbounded_matches_from_daily(self):
        ln = [4.0 + 0.01 * i for i in range(40)]
        rhr = [60.0 - 0.02 * i for i in range(40)]
        inv = investigate_baseline_window(ln, rhr)
        self.assertTrue(inv.unbounded_matches_from_daily)
        self.assertEqual(len(inv.points), 40)
        last = inv.points[-1]
        self.assertEqual(last.days_available, 40)
        # Unbounded (all) mean drifts from the trailing 28/7-day means.
        self.assertIsNotNone(last.all_minus_d28)
        self.assertIsNotNone(last.all_minus_d7)
        self.assertGreater(abs(last.all_minus_d7), abs(last.all_minus_d28))

    def test_short_history_no_divergence(self):
        ln = [4.0, 4.0, 4.0]
        rhr = [58.0, 58.0, 58.0]
        inv = investigate_baseline_window(ln, rhr)
        # Fewer than 28 days -> 28d horizon equals all (divergence 0.0).
        self.assertEqual(inv.max_abs_all_minus_d28, 0.0)
        self.assertEqual(inv.max_abs_all_minus_d7, 0.0)


class RecoveryErrorAttributionTests(unittest.TestCase):
    def test_attribution_uses_genuine_reference(self):
        base = _baseline(14)
        row = analyze_night(
            date_key="2026-11-24",
            ln_rmssd=3.367,
            rhr=77.0,
            sleep_hours=6.35,
            sleep_need_hours=8.0,
            sleep_performance=79.0,
            baseline=base,
            reference_recovery=61.0,
            reference_hrv=29.0,
            reference_rhr=77.0,
        )
        attr = attribute_recovery_error(row, baseline=base)
        self.assertEqual(attr.reference_recovery, 61.0)
        self.assertIsNotNone(attr.total_error)
        self.assertIsNotNone(attr.reference_hrv_component)
        self.assertIsNotNone(attr.reference_rhr_component)
        # Contributions present for hrv and rhr; sleep reference unavailable.
        self.assertIsNotNone(attr.hrv_error_contribution)
        self.assertIsNotNone(attr.rhr_error_contribution)
        self.assertIsNone(attr.sleep_error_contribution)
        self.assertIn(attr.dominant_driver, ("hrv", "rhr"))

    def test_attribution_missing_reference_is_none(self):
        base = _baseline(14)
        row = analyze_night(date_key="d", ln_rmssd=4.1, rhr=56.0, baseline=base)
        attr = attribute_recovery_error(row, baseline=base)
        self.assertIsNone(attr.reference_recovery)
        self.assertIsNone(attr.total_error)
        self.assertIsNone(attr.reference_hrv_component)
        self.assertIsNone(attr.dominant_driver)
        # No genuine reference -> no fabricated contributions.
        self.assertIsNone(attr.hrv_error_contribution)
        self.assertIsNone(attr.rhr_error_contribution)


class OvernightWeightedCandidateTests(unittest.TestCase):
    def test_weighted_candidate_wrapper(self):
        early = NightEpoch(
            start_unix=0,
            rr_ms=(850.0, 860.0, 855.0, 865.0, 852.0, 858.0, 854.0, 862.0, 856.0, 864.0, 851.0, 859.0),
            hr_bpm=60.0,
            sws_probability=0.1,
        )
        late = NightEpoch(
            start_unix=1800,
            rr_ms=(950.0, 960.0, 955.0, 965.0, 952.0, 958.0, 954.0, 962.0, 956.0, 966.0, 951.0, 959.0),
            hr_bpm=52.0,
            sws_probability=0.9,
        )
        hrv, rhr, accepted, total = overnight_weighted_candidate(
            [early, late], late_night_gain=1.0, sws_gain=1.0
        )
        self.assertEqual((accepted, total), (2, 2))
        self.assertIsNotNone(hrv)
        self.assertIsNotNone(rhr)
        # Late, high-SWS epoch has lower HR -> weighted RHR below the early HR.
        self.assertLess(rhr, 60.0)

    def test_weighted_candidate_missing_rr(self):
        epoch = NightEpoch(
            start_unix=0, rr_ms=(), hr_bpm=55.0, sws_probability=0.5
        )
        hrv, rhr, accepted, total = overnight_weighted_candidate([epoch])
        self.assertIsNone(hrv)  # no RR -> no HRV, never fabricated
        self.assertEqual(rhr, 55.0)
        self.assertEqual((accepted, total), (1, 1))


if __name__ == "__main__":
    unittest.main()