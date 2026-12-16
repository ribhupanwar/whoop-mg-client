"""Python parity module & benchmarkable helpers for OpenStrap Incremental Analytics.

Mirrors `ios/Strap/Analysis/IncrementalAnalyticsEngine.swift` (adapted from
OpenStrap/analytics 856a1f2 — AGPL-3.0).
"""

from __future__ import annotations

from dataclasses import dataclass
import math


@dataclass
class RunningMoments:
    count: int = 0
    origin: float = 0.0
    mean_offset: float = 0.0
    m2: float = 0.0

    @property
    def mean(self) -> float | None:
        return None if self.count == 0 else self.origin + self.mean_offset

    @property
    def sample_sd(self) -> float | None:
        return None if self.count < 2 else math.sqrt(max(0.0, self.m2) / (self.count - 1))

    def add(self, x: float) -> None:
        if not math.isfinite(x):
            return
        if self.count == 0:
            self.origin = x
            self.count = 1
            self.mean_offset = 0.0
            self.m2 = 0.0
            return
        centered = x - self.origin
        delta = centered - self.mean_offset
        self.count += 1
        self.mean_offset += delta / self.count
        self.m2 += delta * (centered - self.mean_offset)

    def remove(self, x: float) -> None:
        if not math.isfinite(x) or self.count == 0:
            return
        if self.count == 1:
            self.count = 0
            self.origin = 0.0
            self.mean_offset = 0.0
            self.m2 = 0.0
            return
        centered = x - self.origin
        old_mean = self.mean_offset
        self.count -= 1
        self.mean_offset += (old_mean - centered) / self.count
        self.m2 = max(0.0, self.m2 - (centered - old_mean) * (centered - self.mean_offset))
        if self.count == 1:
            self.m2 = 0.0

    def merge(self, other: RunningMoments) -> None:
        if other.count == 0:
            return
        if self.count == 0:
            self.count = other.count
            self.origin = other.origin
            self.mean_offset = other.mean_offset
            self.m2 = other.m2
            return
        combined = self.count + other.count
        delta = (other.origin - self.origin) + other.mean_offset - self.mean_offset
        self.m2 += other.m2 + delta * delta * self.count * other.count / combined
        self.mean_offset += delta * other.count / combined
        self.count = combined


def lomb_scargle_recurrence(
    times: list[float],
    values: list[float],
    freqs_hz: list[float],
) -> list[tuple[float, float]]:
    """Uniform-grid Numerical Recipes 13.8 Lomb-Scargle recurrence returning (hz, R^2)."""
    n = len(times)
    if n < 4 or len(values) != n or not freqs_hz:
        return []
    mean_y = sum(values) / n
    yc = [v - mean_y for v in values]
    sum_sq = sum(v * v for v in yc)
    if sum_sq <= 0:
        return []
    span = max(times) - min(times)
    if span <= 0:
        return []
    t0 = times[0]
    dts = [ti - t0 for ti in times]
    m = len(freqs_hz)
    step = freqs_hz[1] - freqs_hz[0] if m > 1 else 0.0
    reseed = 32
    uniform = m > 1 and math.isfinite(step)
    if uniform:
        for k in range(1, m):
            anchor = k - (k % reseed)
            drift = abs(freqs_hz[k] - (freqs_hz[anchor] + (k - anchor) * step))
            if not math.isfinite(freqs_hz[k]) or not (2.0 * math.pi * drift * span <= 1e-9):
                uniform = False
                break
    direct_below = 1e-7 * n
    node_below = 1e-18 * n
    c = [0.0] * n
    s = [0.0] * n
    cd = [math.cos(2.0 * math.pi * step * dt) for dt in dts] if uniform else []
    sd = [math.sin(2.0 * math.pi * step * dt) for dt in dts] if uniform else []
    out: list[tuple[float, float]] = []
    for k, f_hz in enumerate(freqs_hz):
        if not math.isfinite(f_hz):
            out.append((f_hz, float("nan")))
            continue
        if f_hz == 0.0:
            out.append((0.0, 0.0))
            continue
        w = 2.0 * math.pi * f_hz
        if not uniform or (k % reseed == 0):
            for i in range(n):
                angle = w * dts[i]
                c[i] = math.cos(angle)
                s[i] = math.sin(angle)
        else:
            for i in range(n):
                ci, si = c[i], s[i]
                cdi, sdi = cd[i], sd[i]
                c[i] = ci * cdi - si * sdi
                s[i] = si * cdi + ci * sdi
        s2 = c2 = yc1 = ys1 = 0.0
        for i in range(n):
            ci, si, yci = c[i], s[i], yc[i]
            s2 += 2.0 * si * ci
            c2 += ci * ci - si * si
            yc1 += yci * ci
            ys1 += yci * si
        two_w_tau = math.atan2(s2, c2)
        c_t = math.cos(0.5 * two_w_tau)
        s_t = math.sin(0.5 * two_w_tau)
        c_2t = math.cos(two_w_tau)
        s_2t = math.sin(two_w_tau)
        c_den = 0.5 * (n + c_2t * c2 + s_2t * s2)
        s_den = n - c_den
        c_num = c_t * yc1 + s_t * ys1
        s_num = c_t * ys1 - s_t * yc1
        if c_den <= direct_below or s_den <= direct_below:
            c_den = s_den = c_num = s_num = 0.0
            for i in range(n):
                ca = c[i] * c_t + s[i] * s_t
                sa = s[i] * c_t - c[i] * s_t
                c_den += ca * ca
                s_den += sa * sa
                c_num += yc[i] * ca
                s_num += yc[i] * sa
        term1 = 0.0 if c_den <= node_below else (c_num * c_num) / c_den
        term2 = 0.0 if s_den <= node_below else (s_num * s_num) / s_den
        explained = max(0.0, min(1.0, (term1 + term2) / sum_sq))
        out.append((f_hz, explained))
    return out


def incremental_hrv_merge(
    beats_ms: list[float],
    times_ms: list[float],
    split_index: int,
) -> tuple[float | None, float | None, int]:
    """Compute incremental (RMSSD, SDNN, pairs) by splitting and merging monoid blocks."""
    def _accum(sub_b: list[float], sub_t: list[float]):
        mom = RunningMoments()
        pairs = 0
        diff_sq = 0.0
        for idx, (rr, tm) in enumerate(zip(sub_b, sub_t)):
            mom.add(rr)
            if idx > 0:
                dt = tm - sub_t[idx - 1]
                if 0.0 <= dt <= rr + 0.5:
                    d = rr - sub_b[idx - 1]
                    diff_sq += d * d
                    pairs += 1
        return mom, pairs, diff_sq, sub_b[-1], sub_t[-1], sub_b[0], sub_t[0]

    left = _accum(beats_ms[:split_index], times_ms[:split_index])
    right = _accum(beats_ms[split_index:], times_ms[split_index:])
    left_mom = left[0]
    left_mom.merge(right[0])
    pairs = left[1] + right[1]
    diff_sq = left[2] + right[2]
    dt_seam = right[6] - left[4]
    if 0.0 <= dt_seam <= right[5] + 0.5:
        d = right[5] - left[3]
        diff_sq += d * d
        pairs += 1
    rmssd = math.sqrt(diff_sq / pairs) if pairs > 0 else None
    return rmssd, left_mom.sample_sd, pairs


def rsa_unambiguous_hz(beat_interval_sec: float, max_supported_hz: float = 0.50) -> float:
    ceiling = min(max_supported_hz, 0.5 / beat_interval_sec) if beat_interval_sec > 0 else max_supported_hz
    if beat_interval_sec <= 0:
        return ceiling
    return min(ceiling, (1.0 / beat_interval_sec) - max_supported_hz)
