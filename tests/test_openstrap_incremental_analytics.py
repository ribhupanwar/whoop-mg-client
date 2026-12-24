import math
from statistics import median
import time
import unittest

from whoop.incremental_analytics import (
    RunningMoments,
    incremental_hrv_merge,
    lomb_scargle_recurrence,
    rsa_unambiguous_hz,
)


def _exact_lomb_scargle(times: list[float], values: list[float], freqs: list[float]) -> list[tuple[float, float]]:
    n = len(times)
    my = sum(values) / n
    yc = [v - my for v in values]
    sum_sq = sum(v * v for v in yc)
    t0 = times[0]
    dts = [ti - t0 for ti in times]
    out = []
    for f in freqs:
        w = 2.0 * math.pi * f
        c = [math.cos(w * dt) for dt in dts]
        s = [math.sin(w * dt) for dt in dts]
        s2 = sum(2 * si * ci for si, ci in zip(s, c))
        c2 = sum(ci * ci - si * si for si, ci in zip(s, c))
        yc1 = sum(y * ci for y, ci in zip(yc, c))
        ys1 = sum(y * si for y, si in zip(yc, s))
        tau2 = math.atan2(s2, c2)
        ct, st = math.cos(0.5 * tau2), math.sin(0.5 * tau2)
        c2t, s2t = math.cos(tau2), math.sin(tau2)
        cden = 0.5 * (n + c2t * c2 + s2t * s2)
        sden = n - cden
        cnum = ct * yc1 + st * ys1
        snum = ct * ys1 - st * yc1
        t1 = (cnum * cnum) / cden if cden > 1e-18 * n else 0.0
        t2 = (snum * snum) / sden if sden > 1e-18 * n else 0.0
        out.append((f, max(0.0, min(1.0, (t1 + t2) / sum_sq))))
    return out


class OpenStrapIncrementalAnalyticsTests(unittest.TestCase):
    def test_lomb_scargle_recurrence_matches_exact_trig_and_is_faster(self):
        times = []
        values = []
        t = 0.0
        for _ in range(1200):
            v = 900.0 + 40.0 * math.sin(2.0 * math.pi * 0.25 * t)
            times.append(t)
            values.append(v)
            t += v / 1000.0
        freqs = [0.15 + i * (0.35 / 140.0) for i in range(141)]

        # Warm both paths with the same fixture used for the parity assertion.
        exact = _exact_lomb_scargle(times, values, freqs)
        fast = lomb_scargle_recurrence(times, values, freqs)
        self.assertEqual(len(fast), len(exact))
        max_err = max(abs(a[1] - b[1]) for a, b in zip(exact, fast))
        self.assertLess(max_err, 1e-11)

        def elapsed_ns(compute):
            start = time.perf_counter_ns()
            _ = compute(times, values, freqs)
            return time.perf_counter_ns() - start

        # Compare adjacent trials with each path first equally often.
        paired_advantages_ns = []
        for pair_index in range(8):
            if pair_index % 2:
                recurrence_ns = elapsed_ns(lomb_scargle_recurrence)
                exact_ns = elapsed_ns(_exact_lomb_scargle)
            else:
                exact_ns = elapsed_ns(_exact_lomb_scargle)
                recurrence_ns = elapsed_ns(lomb_scargle_recurrence)
            paired_advantages_ns.append(exact_ns - recurrence_ns)
        self.assertGreater(
            median(paired_advantages_ns), 0,
            f"Recurrence must be faster (exact − recurrence per pair, ns: {paired_advantages_ns})",
        )

    def test_running_moments_and_incremental_hrv_monoid(self):
        beats = [860.0 + (i % 5) * 15.0 for i in range(200)]
        times = []
        cur = 0.0
        for i, rr in enumerate(beats):
            cur += rr
            if i == 80:
                cur += 4000.0
            times.append(cur)

        rmssd, sdnn, pairs = incremental_hrv_merge(beats, times, 95)
        self.assertEqual(pairs, 198)
        m = RunningMoments()
        for b in beats:
            m.add(b)
        self.assertAlmostEqual(sdnn, m.sample_sd, places=11)
        self.assertIsNotNone(rmssd)

    def test_rsa_unambiguous_limit_at_low_hr(self):
        self.assertAlmostEqual(rsa_unambiguous_hz(4.0 / 3.0), 0.25, places=9)


if __name__ == "__main__":
    unittest.main()
