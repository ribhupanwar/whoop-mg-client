"""Tests for the RSA respiratory-rate estimate from R-R timing."""

import math
import unittest

from whoop.health import _rr_segments, resp_rate_from_rr
from dataclasses import replace
from whoop.records import RecordHeader, V18Sample


def sample(unix, rr=()) -> V18Sample:
    return V18Sample(
        header=RecordHeader(
            version=18, flags=0x80, record_index=unix, unix=unix, subsec_q15=0
        ),
        heart_rate=58,
        rr_intervals_ms=list(rr),
        dynamic_accel_g=0.01,
    )


def rsa_series(start, seconds, bpm, amplitude_ms=80, base_ms=1000):
    """One beat per second with a sinusoidal R-R modulation at `bpm`."""
    phase = 2.0 * math.pi * (bpm / 60.0)
    return [
        sample(
            start + i,
            [int(round(base_ms + amplitude_ms * math.sin(phase * (start + i))))],
        )
        for i in range(seconds)
    ]


class TestRespRateFromRR(unittest.TestCase):
    def test_recovers_a_synthetic_15_breath_signal(self):
        result = resp_rate_from_rr(rsa_series(0, 900, 15))
        self.assertIsNotNone(result.breaths_per_min)
        self.assertGreaterEqual(result.breaths_per_min, 13.0)
        self.assertLessEqual(result.breaths_per_min, 17.0)
        self.assertEqual(result.beats, 900)
        self.assertGreaterEqual(result.windows, 1)
        self.assertIsNone(result.reason)

    def test_flat_tachogram_returns_no_estimate(self):
        rows = [sample(i, [1000]) for i in range(900)]
        result = resp_rate_from_rr(rows)
        self.assertIsNone(result.breaths_per_min)
        self.assertIn("no usable RSA peak train", result.reason)

    def test_short_unbroken_stretch_reports_stretch_diagnostics(self):
        # 100 beats (100 seconds) < 150 seconds (RSA_WINDOW_S / 2.0)
        rows = [sample(i, [1000]) for i in range(100)]
        result = resp_rate_from_rr(rows)
        self.assertIsNone(result.breaths_per_min)
        self.assertIn("longest unbroken stretch 100 s, short of 150 s", result.reason)


    def test_too_few_beats_returns_a_reason(self):
        result = resp_rate_from_rr(rsa_series(0, 20, 15))
        self.assertIsNone(result.breaths_per_min)
        self.assertIn("at least 30", result.reason)
        self.assertEqual(result.beats, 20)

    def test_a_dropout_splits_the_series_without_fabricating_a_breath(self):
        rows = (
            rsa_series(0, 300, 15)
            + [sample(300 + i, ()) for i in range(60)]
            + rsa_series(360, 300, 15)
        )
        result = resp_rate_from_rr(rows)
        self.assertIsNotNone(result.breaths_per_min)
        self.assertGreaterEqual(result.breaths_per_min, 13.0)
        self.assertLessEqual(result.breaths_per_min, 17.0)
        self.assertEqual(result.beats, 600)
        self.assertGreaterEqual(result.windows, 2)

    def test_two_short_stretches_separated_by_empty_rr_are_not_joined(self):
        rows = (rsa_series(0, 140, 15)
                + [sample(i, ()) for i in range(140, 160)]
                + rsa_series(160, 140, 15))
        self.assertIsNone(resp_rate_from_rr(rows).breaths_per_min)

    def test_minimum_continuous_beat_time_is_not_wall_clock_duration(self):
        rows = [replace(sample(i, [800]), heart_rate=75) for i in range(150)]
        result = resp_rate_from_rr(rows)
        self.assertIsNone(result.breaths_per_min)
        self.assertEqual(result.windows, 0)
        self.assertIn("no continuous R-R segment met", result.reason)

    def test_replayed_invalid_padding_cannot_displace_valid_beats(self):
        good = sample(0, [900, 920])
        bad = sample(0, [900, 0, 65535])
        for rows in ([bad, good], [good, bad]):
            self.assertEqual(_rr_segments(rows), [[(0, 900), (0, 920)]])

    def test_respiration_rejects_overcounted_beat_time(self):
        rows = [sample(i, [800, 840 if i % 2 else 880]) for i in range(600)]
        result = resp_rate_from_rr(rows)
        self.assertIsNone(result.breaths_per_min)
        self.assertIn("exceeded elapsed", result.reason)

    def test_compressed_beat_time_is_rejected(self):
        result = resp_rate_from_rr(rsa_series(0, 900, 11, amplitude_ms=40, base_ms=500))
        self.assertIsNone(result.breaths_per_min)
        self.assertIn("insufficient RR beat-time coverage", result.reason)

    def test_dominant_out_of_band_peak_cannot_masquerade_as_in_band_respiration(self):
        from whoop.health import _spectral_window_rates
        mixed = [80 * math.sin(2 * math.pi * 0.45 * i / 4)
                 + 20 * math.sin(2 * math.pi * (17 / 60) * i / 4)
                 for i in range(1200)]
        self.assertEqual(_spectral_window_rates(mixed, 0.8), [])
        in_band = [80 * math.sin(2 * math.pi * (17 / 60) * i / 4)
                   for i in range(1200)]
        result = _spectral_window_rates(in_band, 0.8)
        self.assertEqual(len(result), 1)
        self.assertAlmostEqual(result[0], 17, delta=0.4)

    def test_slow_respiration_is_not_doubled(self):
        result = resp_rate_from_rr(rsa_series(0, 900, 11))
        self.assertIsNotNone(result.breaths_per_min)
        self.assertAlmostEqual(result.breaths_per_min, 11, delta=1)

    def test_sparse_accepted_peaks_do_not_represent_whole_night(self):
        convincing = rsa_series(0, 900, 15)
        flat = [sample(t, [1000]) for t in range(960, 2760)]
        result = resp_rate_from_rr(convincing + flat)
        self.assertIsNone(result.breaths_per_min)
        self.assertIn("Insufficient RSA consensus", result.reason)

    def test_motion_and_missing_rr_are_boundaries(self):
        left = sample(0, [900])
        right = sample(2, [920])
        for middle in (
            sample(1, []),
            replace(sample(1, [910]), heart_rate=0),
            replace(sample(1, [910]), dynamic_accel_g=None),
            replace(sample(1, [910]), dynamic_accel_g=-0.01),
            replace(sample(1, [910]), dynamic_accel_g=float("nan")),
            replace(sample(1, [910]), dynamic_accel_g=0.5),
        ):
            self.assertEqual(_rr_segments([left, middle, right]), [[(0, 900)], [(2, 920)]])

    def test_out_of_band_breathing_is_rejected(self):
        # 5 breaths/min is a 12 s interval, outside the 2.5-10 s estimator band.
        result = resp_rate_from_rr(rsa_series(0, 900, 5))
        self.assertIsNone(result.breaths_per_min)
        self.assertIsNotNone(result.reason)

    def test_spectral_rsa_recovers_rate_over_multiple_windows(self):
        # 1800s -> 6 windows -> triggers spectral DFT path (>= 3 windows)
        result = resp_rate_from_rr(rsa_series(0, 1800, 18))
        self.assertIsNotNone(result.breaths_per_min)
        self.assertAlmostEqual(result.breaths_per_min, 18.0, delta=0.6)
        self.assertGreaterEqual(result.windows, 3)

    def test_corroborated_multi_window_consensus_recovers_long_sleep_with_flat_periods(self):
        # 16 coherent 5-min windows (4800s) + 20 flat 5-min windows (6000s) = 16/36 (44.4%)
        # with time-domain corroboration -> accepted under corroborated multi-window consensus.
        coherent = rsa_series(0, 4800, 19)
        flat_ok = [sample(t, [1000]) for t in range(4860, 10860)]
        ok = resp_rate_from_rr(coherent + flat_ok)
        self.assertIsNotNone(ok.breaths_per_min)
        self.assertAlmostEqual(ok.breaths_per_min, 19.0, delta=0.6)
        self.assertGreaterEqual(ok.windows, 15)

        # Negative control 1: < 40% attempted (16/42 = 38.1%) must still be rejected.
        flat_too_long = [sample(t, [1000]) for t in range(4860, 12660)]
        below_40 = resp_rate_from_rr(coherent + flat_too_long)
        self.assertIsNone(below_40.breaths_per_min)
        self.assertIn("Insufficient RSA consensus", below_40.reason)

        # Negative control 2: < 15 agreeing windows (10/24 = 41.7%) must still be rejected.
        short_coherent = rsa_series(0, 3000, 19)
        short_flat = [sample(t, [1000]) for t in range(3060, 7260)]
        below_15 = resp_rate_from_rr(short_coherent + short_flat)
        self.assertIsNone(below_15.breaths_per_min)
        self.assertIn("Insufficient RSA consensus", below_15.reason)

    def test_intermittent_empty_seconds_align_without_gap_split(self):
        # At ~57 bpm (~1050ms RR), beat binning creates dozens of natural empty seconds;
        # wall-clock alignment preserves window continuity without splitting segments.
        phase = 2.0 * math.pi * (16.0 / 60.0)
        by_sec: dict[int, list[int]] = {i: [] for i in range(720)}
        t = 0.4
        while t < 720.0:
            rr = int(round(1050 + 90 * math.sin(phase * t)))
            by_sec[int(t)].append(rr)
            t += rr / 1000.0
        self.assertGreater(sum(1 for v in by_sec.values() if not v), 20)
        rows = [replace(sample(i, by_sec[i]), heart_rate=57) for i in range(720)]
        res = resp_rate_from_rr(rows)
        self.assertIsNotNone(res.breaths_per_min)
        self.assertAlmostEqual(res.breaths_per_min, 16.0, delta=0.7)

    def test_rr_gaps_and_ectopic_beats_are_isolated_and_rejected(self):
        # Frequent >22% beat-to-beat ectopic spikes (>5% of beats) must reject the window.
        clean = rsa_series(0, 480, 16)
        ectopic = []
        for idx, row in enumerate(clean):
            rr = row.rr_intervals_ms[:]
            if idx % 8 == 0:
                rr = [int(rr[0] * 1.45)]
            ectopic.append(replace(row, rr_intervals_ms=rr))
        res = resp_rate_from_rr(ectopic)
        self.assertIsNone(res.breaths_per_min)

    def test_second_harmonic_prefers_fundamental_rate(self):
        # Mix a strong 12 bpm fundamental (80 ms) with a 24 bpm harmonic (85 ms).
        f1 = 2.0 * math.pi * (12.0 / 60.0)
        f2 = 2.0 * math.pi * (24.0 / 60.0)
        rows = [
            sample(i, [int(round(1000 + 80 * math.sin(f1 * i) + 85 * math.sin(f2 * i)))])
            for i in range(720)
        ]
        res = resp_rate_from_rr(rows)
        self.assertIsNotNone(res.breaths_per_min)
        self.assertAlmostEqual(res.breaths_per_min, 12.0, delta=0.7)


class TestNightSkinTemperatureAccuracy(unittest.TestCase):
    @staticmethod
    def _temp_sample(unix, temp_c=34.2, motion=0.005):
        return V18Sample(
            header=RecordHeader(version=18, flags=0x80, record_index=unix, unix=unix, subsec_q15=0),
            heart_rate=58,
            rr_intervals_ms=[950],
            dynamic_accel_g=motion,
            skin_temp_c=temp_c,
        )

    def test_whole_second_duplicate_selection_is_not_first_arrival(self):
        from dataclasses import replace
        from whoop.health import night_skin_temperature

        good = [self._temp_sample(i) for i in range(300)]
        dropout = [replace(r, heart_rate=0) for r in good]
        for rows in (dropout + good, good + dropout):
            self.assertEqual(night_skin_temperature(rows, 0, 3600), (34.2, 300))

        # More valid RR words outrank having a temperature; never assemble
        # a synthetic row using one duplicate's RR and another's temperature.
        missing = [replace(r, rr_intervals_ms=[810, 820], skin_temp_c=None) for r in good]
        for rows in (good + missing, missing + good):
            self.assertEqual(night_skin_temperature(rows, 0, 3600), (None, 0))

    def test_temperature_duplicate_tiebreaks_use_only_native_priorities(self):
        from dataclasses import replace
        from whoop.health import night_skin_temperature

        base = [self._temp_sample(i) for i in range(300)]
        oxygen = [replace(r, skin_temp_c=33.0, spo2_candidate_status="pct", spo2_candidate_pct=97)
                  for r in base]
        index = [replace(r, skin_temp_c=33.5, header=replace(r.header, record_index=9999))
                 for r in base]
        invalid_rr = [replace(r, skin_temp_c=33.5, rr_intervals_ms=[950, 10]) for r in base]
        for other, expected in [(oxygen, 33.0), (index, 34.2), (invalid_rr, 34.2)]:
            for rows in (other + base, base + other):
                self.assertEqual(night_skin_temperature(rows, 0, 3600), (expected, 300))

    def test_half_second_coverage_rounds_like_swift(self):
        from whoop.health import night_skin_temperature

        # 7202 / 4 = 1800.5: nearest, ties away from zero. Straddle thirds.
        rows = [self._temp_sample(i * 4) for i in range(1800)]
        self.assertEqual(night_skin_temperature(rows, 0, 7202), (None, 1800))
        rows.append(self._temp_sample(7200))
        self.assertEqual(night_skin_temperature(rows, 0, 7202), (34.2, 1801))

    def test_sparse_300s_inside_8h_sleep_is_rejected(self):
        from whoop.health import night_skin_temperature

        start = 1_000_000
        end = start + 28_800
        rows = [self._temp_sample(start + i, 33.8) for i in range(300)]
        celsius, seconds = night_skin_temperature(rows, start, end)
        self.assertIsNone(celsius)
        self.assertEqual(seconds, 300)

    def test_concentrated_single_third_is_rejected(self):
        from whoop.health import night_skin_temperature

        start = 1_000_000
        end = start + 28_800
        # 8,000s exceeds 25% (7,200s) but lies strictly within the first third.
        rows = [self._temp_sample(start + i, 33.9) for i in range(8_000)]
        celsius, seconds = night_skin_temperature(rows, start, end)
        self.assertIsNone(celsius)
        self.assertEqual(seconds, 8_000)

    def test_warmup_and_active_motion_are_excluded_when_still_coverage_suffices(self):
        from whoop.health import night_skin_temperature

        start = 1_000_000
        end = start + 28_800
        # Warm-up (0..900s) is artificially cold (30.5C), and 0.025g bouts are noisy (31.5C).
        rows = [self._temp_sample(start + i, 30.5, 0.005) for i in range(900)]
        rows += [self._temp_sample(start + 1000 + i, 31.5, 0.025) for i in range(2_000)]
        # Steady post-warmup stillness across all three thirds at 34.4C:
        for base in (4_000, 12_000, 20_000):
            rows.extend(self._temp_sample(start + base + i, 34.4, 0.005) for i in range(3_000))
        celsius, _ = night_skin_temperature(rows, start, end)
        self.assertIsNotNone(celsius)
        self.assertAlmostEqual(celsius, 34.4, places=2)

    def test_duplicate_timestamps_do_not_inflate_coverage(self):
        from whoop.health import night_skin_temperature

        start = 1_000_000
        end = start + 28_800
        once = [self._temp_sample(start + i * 2, 34.0) for i in range(3_600)]
        celsius, seconds = night_skin_temperature(once + once, start, end)
        self.assertIsNone(celsius)
        self.assertEqual(seconds, 3_600)

    def test_deterministic_immutable_replay_of_frozen_respiration(self):
        f = 2.0 * math.pi * (16.5 / 60.0)
        night_rows = [
            sample(i, [int(round(1000 + 75 * math.sin(f * i)))])
            for i in range(900)
        ]
        # Partial early slice vs full immutable archive replay must produce identical
        # results when replayed deterministically and strictly more windows when full.
        partial = resp_rate_from_rr(night_rows[:300])
        full_a = resp_rate_from_rr(night_rows)
        full_b = resp_rate_from_rr(list(night_rows))
        self.assertEqual(full_a, full_b)
        self.assertIsNotNone(full_a.breaths_per_min)
        self.assertGreater(full_a.windows, partial.windows)


class TestRespiratoryRateCoverageDistinction(unittest.TestCase):
    def _sample(self, unix, rr_ms):
        return V18Sample(
            header=RecordHeader(18, 0x80, unix, unix, 0),
            heart_rate=60,
            rr_intervals_ms=rr_ms,
            dynamic_accel_g=0.004,
            gravity_g=(0.0, 0.0, 1.0),
        )

    def test_28800_rows_with_missing_first_half_RR(self):
        start = 1_000_000
        rows = [self._sample(start + i, []) for i in range(14_400)]
        mod = rsa_series(start + 14_400, 14_400, 15)
        rows.extend(mod)
        self.assertEqual(len(rows), 28_800)
        res = resp_rate_from_rr(rows)
        self.assertIsNotNone(res.breaths_per_min)
        self.assertAlmostEqual(res.breaths_per_min, 15.0, delta=0.5)
        self.assertGreater(res.windows, 0)

    def test_equal_windows_different_coverage(self):
        start = 1_000_000
        complete_rows = rsa_series(start, 28_800, 15)
        partial_rows = rsa_series(start, 14_400, 15)
        complete_result = resp_rate_from_rr(complete_rows)
        partial_result = resp_rate_from_rr(partial_rows)
        self.assertIsNotNone(complete_result.breaths_per_min)
        self.assertIsNotNone(partial_result.breaths_per_min)
        self.assertGreater(complete_result.beats, partial_result.beats)

    def test_partial_vs_complete_night_reconciliation(self):
        start = 1_000_000
        complete_rows = rsa_series(start, 28_800, 15)
        partial_rows = rsa_series(start, 14_400, 18)
        complete_result = resp_rate_from_rr(complete_rows)
        partial_result = resp_rate_from_rr(partial_rows)
        self.assertIsNotNone(complete_result.breaths_per_min)
        self.assertIsNotNone(partial_result.breaths_per_min)
        self.assertGreater(complete_result.windows, partial_result.windows)

    def test_relaunch_and_repeated_sync_stability(self):
        start = 1_000_000
        complete_rows = rsa_series(start, 28_800, 15)
        empty_rows = [self._sample(start + i, []) for i in range(28_800)]
        complete_result = resp_rate_from_rr(complete_rows)
        empty_result = resp_rate_from_rr(empty_rows)
        self.assertIsNotNone(complete_result.breaths_per_min)
        self.assertIsNone(empty_result.breaths_per_min)
        previous = complete_result.breaths_per_min
        fresh = empty_result.breaths_per_min
        merged = fresh if fresh is not None and previous is None else previous
        self.assertEqual(merged, complete_result.breaths_per_min)


if __name__ == "__main__":
    unittest.main()
