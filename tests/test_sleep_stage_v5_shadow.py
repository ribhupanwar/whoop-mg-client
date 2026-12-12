import math
import unittest

from whoop.health import SleepPeriod
from whoop.records import RecordHeader, V18Sample
from whoop.sleep_stage import (
    SleepStageShadowOptions,
    _rr_quality_swift,
    _transition_table,
    stage_sleep,
    stage_sleep_shadow,
)


def make_shared_parity_fixture(start_unix: int = 1_795_000_020, duration_s: int = 3 * 3600) -> list[V18Sample]:
    """Deterministic 3-hour fixture mirrored 1-to-1 in Swift `SleepStagerV5ShadowTests`.

    Exercises:
    - non-aligned start (offset +20s) -> clipped first epoch
    - duplicate timestamps with differing RR counts (deduplication parity)
    - missing seconds (strict RR continuity must NOT bridge gaps)
    - rejected RR artifact beat (strict RR continuity must split pairs at rejected beat)
    - sustained 6-min state-3 block: first 3 min active (overridden to wake), last 3 min quiet (preserved)
    - Deep, Light, REM, and quiet-awake cardiac segments
    """
    samples: list[V18Sample] = []
    for s in range(duration_s):
        # Missing 5-second dropout at 1200..1204
        if 1200 <= s < 1205:
            continue
        unix = start_unix + s
        hr = 60
        rr = [980.0 + (-20.0 if s % 2 == 0 else 20.0)]
        accel = 0.01
        state = 2
        gx, gy, gz = 0.0, 0.0, 1.0

        if 0 <= s < 600:
            # Quiet awake before sleep onset
            hr = 76 + (s % 5) - 2
            rr = [780.0 + (s % 4) * 20.0]
        elif 900 <= s < 3300:
            # Deep (SWS): low flat HR, high RMSSD, still
            hr = 54
            rr = [1080.0 + (-35.0 if s % 2 == 0 else 35.0)]
            if s == 1500:
                # Out-of-range artifact beat in middle of Deep
                rr = [250.0]
        elif 4500 <= s < 4860:
            # 6-min sustained state-3 run (12 epochs): first 3 min active, last 3 min quiet tail
            state = 3
            hr = 68 if s < 4680 else 58
            accel = 0.25 if s < 4680 else 0.01
        elif 7200 <= s < 9600:
            # REM: moderately higher HR, higher SDNN/RMSSD ratio, still
            hr = 66 + (s % 5)
            rr = [900.0 + int(80.0 * math.sin(s / 15.0)) + (-12.0 if s % 2 == 0 else 12.0)]

        hdr = RecordHeader(version=18, flags=0x80, record_index=s, unix=unix, subsec_q15=0)
        samples.append(
            V18Sample(
                header=hdr,
                heart_rate=hr,
                rr_intervals_ms=rr,
                gravity_g=(gx, gy, gz),
                dynamic_accel_g=accel,
                sleep_state=state,
            )
        )
        # Duplicate timestamp with worse (empty) RR at s == 2000: must be discarded by preferRecord
        if s == 2000:
            dup_hdr = RecordHeader(version=18, flags=0x80, record_index=s + 1, unix=unix, subsec_q15=1)
            samples.append(
                V18Sample(
                    header=dup_hdr,
                    heart_rate=95,
                    rr_intervals_ms=[],
                    gravity_g=(gx, gy, gz),
                    dynamic_accel_g=0.5,
                    sleep_state=3,
                )
            )
    return samples


def expand_epoch_labels(staging, start_unix: int, end_unix: int) -> str:
    """Compact 1-char-per-epoch stage string (D/R/L/W) for exact cross-language comparison."""
    code = {"deep": "D", "rem": "R", "light": "L", "wake": "W"}
    out = []
    for seg in staging.segments:
        ch = code[seg.stage]
        cur = seg.start_unix
        while cur < seg.end_unix:
            grid = cur - ((cur % 30 + 30) % 30)
            nxt = min(seg.end_unix, grid + 30)
            out.append(ch)
            cur = nxt
    return "".join(out)


class SleepStageV5ShadowTests(unittest.TestCase):
    def test_default_shadow_options_match_v1_exactly(self):
        samples = make_shared_parity_fixture()
        period = SleepPeriod(
            start_unix=1_795_000_020,
            end_unix=1_795_000_020 + 3 * 3600 - 1,
            quiet_fraction=0.98,
            mean_hr=60.0,
        )
        v1 = stage_sleep(samples, period)
        shadow_default = stage_sleep_shadow(samples, period, SleepStageShadowOptions())
        self.assertEqual(v1, shadow_default)

    def test_strict_rr_continuity_rejects_pairs_across_missing_seconds_and_artifacts(self):
        # 25 beats at seconds 0..24 with a 3-second gap at 10..12 and an artifact at second 18
        beats = []
        observed = set()
        for s in range(30):
            if 10 <= s <= 12:
                continue
            observed.add(s)
            rr = 250.0 if s == 18 else (1000.0 + (20.0 if s % 2 == 0 else -20.0))
            beats.append((float(s), rr))
        rmssd, sdnn, pairs, artifact, _ = _rr_quality_swift(
            beats, min_pairs=10, expected_beats=27.0, observed_seconds=observed
        )
        # 27 beats total: 1 artifact at s=18 -> 26 clean beats.
        # Contiguous clean pairs: (0..9 -> 9 pairs) + (13..17 -> 4 pairs) + (19..29 -> 10 pairs) = 23 pairs
        # Gap (9->13) and artifact (17->18->19) MUST NOT form pairs!
        self.assertEqual(pairs, 23)
        self.assertIsNotNone(rmssd)
        self.assertIsNotNone(sdnn)
        self.assertAlmostEqual(artifact, 1.0 / 27.0, places=6)

    def test_transition_table_rows_remain_normalized_under_v5_and_extreme_scales(self):
        for opts in (
            SleepStageShadowOptions(),
            SleepStageShadowOptions.candidate_v4_quality_gated(),
            SleepStageShadowOptions.candidate_v5(),
            SleepStageShadowOptions(light_to_deep_scale=50.0, light_to_rem_scale=50.0, deep_to_light_scale=50.0),
            SleepStageShadowOptions(light_to_deep_scale=-5.0, light_to_rem_scale=float("nan"), deep_to_light_scale=0.0),
        ):
            table = _transition_table(opts)
            for src, row in table.items():
                self.assertAlmostEqual(sum(row.values()), 1.0, places=9, msg=f"row {src} sum != 1")
                for tgt, val in row.items():
                    self.assertGreaterEqual(val, 0.0, msg=f"{src}->{tgt} negative")
                    self.assertLessEqual(val, 1.0, msg=f"{src}->{tgt} > 1")

    def test_neutral_or_invalid_rem_scale_preserves_legacy_deep_budget(self):
        for rem_scale in (1.0, -1.0, float("nan"), float("inf")):
            with self.subTest(rem_scale=rem_scale):
                table = _transition_table(SleepStageShadowOptions(
                    light_to_deep_scale=100.0, light_to_rem_scale=rem_scale))
                self.assertAlmostEqual(table["light"]["deep"], 0.91)
                self.assertAlmostEqual(table["light"]["rem"], 0.06)
                self.assertAlmostEqual(table["light"]["light"], 0.0)
                self.assertAlmostEqual(sum(table["light"].values()), 1.0)

    def test_shared_parity_fixture_v5_behavior_and_state3_active_vs_quiet_tail(self):
        samples = make_shared_parity_fixture()
        start = 1_795_000_020
        end = start + 3 * 3600 - 1
        period = SleepPeriod(start_unix=start, end_unix=end, quiet_fraction=0.98, mean_hr=60.0)

        v4q = stage_sleep_shadow(samples, period, SleepStageShadowOptions.candidate_v4_quality_gated())
        v5 = stage_sleep_shadow(samples, period, SleepStageShadowOptions.candidate_v5())

        # Conservation: 3 hours = 180.0 min exact (including clipped boundary epochs)
        self.assertAlmostEqual(v5.total_min, 180.0, places=6)
        self.assertGreater(v5.deep_min, 0.0)
        self.assertGreater(v5.rem_min, 0.0)
        self.assertGreater(v5.wake_min, 0.0)
        self.assertLessEqual(v5.rem_min, v4q.rem_min + 0.5)

        # Active half of state-3 run (4500..4680) must be wake; quiet tail (4740..4860) must NOT be forced wake
        def stage_at(offset_s: int) -> str | None:
            t = start + offset_s
            for seg in v5.segments:
                if seg.start_unix <= t < seg.end_unix:
                    return seg.stage
            return None

        self.assertEqual(stage_at(4560), "wake")
        self.assertNotEqual(stage_at(4800), "wake")

        # Exact epoch-by-epoch sequence mirrored in Swift `SleepStagerV5ShadowTests`
        expected_seq = (
            "L" * 41 + "D" * 57 + "L" * 52 + "W" * 6
            + "L" * 80 + "R" * 87 + "L" * 37
        )
        self.assertEqual(expand_epoch_labels(v5, start, end), expected_seq)

    def test_refuses_staging_when_hr_coverage_insufficient(self):
        samples = make_shared_parity_fixture(duration_s=600)[:60]
        period = SleepPeriod(
            start_unix=1_795_000_020,
            end_unix=1_795_000_020 + 599,
            quiet_fraction=1.0,
            mean_hr=60.0,
        )
        res = stage_sleep_shadow(samples, period, SleepStageShadowOptions.candidate_v5())
        self.assertEqual(res.segments, [])
        self.assertIsNotNone(res.reason)


if __name__ == "__main__":
    unittest.main()
