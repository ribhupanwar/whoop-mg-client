import math
import unittest
from unittest import mock

from whoop.incremental_analytics import lomb_scargle_recurrence


def _exact_lomb_scargle(times, values, freqs):
    n = len(times)
    my = sum(values) / n
    yc = [v - my for v in values]
    sum_sq = sum(v * v for v in yc)
    dts = [ti - times[0] for ti in times]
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


def _counted(fn):
    """Count math.cos/math.sin calls made by fn without changing its result."""
    real_cos, real_sin = math.cos, math.sin
    calls = {"n": 0}

    def cos(x):
        calls["n"] += 1
        return real_cos(x)

    def sin(x):
        calls["n"] += 1
        return real_sin(x)

    with mock.patch.object(math, "cos", cos), mock.patch.object(math, "sin", sin):
        result = fn()
    return result, calls["n"]


class LombScargleWorkContractTests(unittest.TestCase):
    """Deterministic replacement for the wall-clock speed assertion.

    The original test asserted dt_exact > dt_fast, which is a property of the
    machine, not of the algorithm, and flaked on a loaded macOS 3.13 runner
    (0.0431 s vs 0.0458 s). Work complexity is the real invariant: the exact
    transform evaluates trig for every (frequency, sample) pair, while the
    recurrence evaluates trig only at rescan frequencies plus a constant per
    frequency. Counting trig calls is scheduler-independent and strictly
    stronger against algorithmic regressions.
    """

    def _series(self):
        times, values, t = [], [], 0.0
        for _ in range(1200):
            v = 900.0 + 40.0 * math.sin(2.0 * math.pi * 0.25 * t)
            times.append(t)
            values.append(v)
            t += v / 1000.0
        freqs = [0.15 + i * (0.35 / 140.0) for i in range(141)]
        return times, values, freqs

    def test_recurrence_matches_exact_values(self):
        times, values, freqs = self._series()
        exact = _exact_lomb_scargle(times, values, freqs)
        fast = lomb_scargle_recurrence(times, values, freqs)
        self.assertEqual(len(fast), len(exact))
        max_err = max(abs(a[1] - b[1]) for a, b in zip(exact, fast))
        self.assertLess(max_err, 1e-11)

    def test_recurrence_uses_far_fewer_trig_calls_than_exact(self):
        times, values, freqs = self._series()
        _, exact_calls = _counted(lambda: _exact_lomb_scargle(times, values, freqs))
        _, fast_calls = _counted(lambda: lomb_scargle_recurrence(times, values, freqs))
        n, m = len(times), len(freqs)
        # Exact: cos+sin per (frequency, sample) plus four reconstruct terms.
        self.assertEqual(exact_calls, m * (2 * n + 4))
        # Recurrence on a uniform grid: one cos+sin pair for the step vectors,
        # then one pair per rescan frequency (every 32nd, starting at k=0),
        # then four reconstruct terms per frequency.
        self.assertEqual(fast_calls, 2 * n + ((m - 1) // 32 + 1) * 2 * n + 4 * m)
        self.assertGreater(exact_calls / fast_calls, 10.0)


if __name__ == "__main__":
    unittest.main()
