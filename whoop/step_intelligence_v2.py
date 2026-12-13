"""Step Intelligence & Automatic Activity Accuracy V2 (Python parity & shadow research).

Matches `ios/Strap/Analysis/LiveGaitPedometer.swift` and
`ios/Strap/Analysis/StepActivityIntelligenceV2.swift` in pure Python stdlib
so all six CI protocol-test environments execute without third-party dependencies.
"""

from __future__ import annotations

import math
import operator
import struct
from dataclasses import dataclass, field

GYRO_RAIL_THRESHOLD_DPS = 1999.9


def is_valid_gyro_sample(gx: float, gy: float, gz: float) -> bool:
    return (
        math.isfinite(gx)
        and math.isfinite(gy)
        and math.isfinite(gz)
        and abs(gx) < GYRO_RAIL_THRESHOLD_DPS
        and abs(gy) < GYRO_RAIL_THRESHOLD_DPS
        and abs(gz) < GYRO_RAIL_THRESHOLD_DPS
    )


def parabolic_offset(ym: float, y0: float, yp: float) -> float:
    denom = ym - 2.0 * y0 + yp
    if denom >= -1e-12:
        return 0.0
    delta = 0.5 * (ym - yp) / denom
    return min(0.5, max(-0.5, delta))


def robust_cadence_spm(ipis: list[float]) -> float:
    valid = [x for x in ipis if math.isfinite(x) and 0.24 <= x <= 2.0]
    if not valid:
        return 0.0
    if len(valid) == 1:
        return 60.0 / valid[0]
    s = sorted(valid)
    mid = len(s) // 2
    m0 = 0.5 * (s[mid - 1] + s[mid]) if len(s) % 2 == 0 else s[mid]
    flt = [x for x in s if 0.65 * m0 <= x <= 1.45 * m0]
    if len(flt) < 2:
        flt = s
    if len(flt) >= 4:
        q1 = len(flt) // 4
        q3 = len(flt) - q1
        sl = flt[q1:q3]
        ipi = sum(sl) / len(sl)
    else:
        m = len(flt) // 2
        ipi = 0.5 * (flt[m - 1] + flt[m]) if len(flt) % 2 == 0 else flt[m]
    return 60.0 / ipi if ipi > 0 else 0.0


def correlation(values: list[float], lag: int) -> float:
    if lag <= 0 or lag >= len(values):
        return 0.0
    n = len(values) - lag
    a = values[:n]
    b = values[lag:]
    dot = sum(map(operator.mul, a, b))
    left = sum(map(operator.mul, a, a))
    right = sum(map(operator.mul, b, b))
    denom = math.sqrt(left * right)
    return dot / denom if denom > 0 else 0.0


def centered_mean(values: list[float], half_window: int) -> list[float]:
    if not values:
        return []
    n = len(values)
    half = max(0, half_window)
    prefix = [0.0] * (n + 1)
    for i, v in enumerate(values):
        prefix[i + 1] = prefix[i] + v
    out = [0.0] * n
    for i in range(n):
        lo = max(0, i - half)
        hi = min(n, i + half + 1)
        out[i] = (prefix[hi] - prefix[lo]) / (hi - lo)
    return out


def estimate_local_periods(
    signal: list[float], sample_rate_hz: float
) -> list[tuple[float | None, float]]:
    block = max(1, round(sample_rate_hz / 25.0))
    fs = sample_rate_hz / block
    downsampled = [
        sum(signal[s : s + block]) / block
        for s in range(0, len(signal) - block + 1, block)
    ]
    win = min(len(downsampled), round(4.0 * fs))
    hop = max(1, round(fs))
    if len(downsampled) < round(2.5 * fs) or win < 15:
        return []

    p1 = [0.0] * (len(downsampled) + 1)
    p2 = [0.0] * (len(downsampled) + 1)
    for i, v in enumerate(downsampled):
        p1[i + 1] = p1[i] + v
        p2[i + 1] = p2[i] + v * v

    raw: list[tuple[float | None, float]] = []
    for start in range(0, len(downsampled) - win + 1, hop):
        mean = (p1[start + win] - p1[start]) / win
        variance = (p2[start + win] - p2[start]) / win - mean * mean
        if variance < 0.025 * 0.025:
            raw.append((None, 0.0))
            continue
        centered = [downsampled[start + idx] - mean for idx in range(win)]
        lo = max(2, int(0.24 * fs))
        hi = min(int(1.65 * fs), len(centered) - max(6, int(0.32 * fs)) - 1)
        if hi <= lo + 2:
            raw.append((None, 0.0))
            continue
        ac = [correlation(centered, lag) for lag in range(lo - 1, hi + 2)]
        cands: list[tuple[int, float, float]] = []
        for lag in range(lo, hi + 1):
            idx = lag - lo + 1
            if ac[idx] >= ac[idx - 1] and ac[idx] >= ac[idx + 1] and ac[idx] > 0.20:
                frac = parabolic_offset(ac[idx - 1], ac[idx], ac[idx + 1])
                cands.append((lag, lag + frac, ac[idx]))
        if not cands:
            raw.append((None, 0.0))
            continue
        best = max(c[2] for c in cands)
        chosen_lag, chosen_f, chosen_ac = next(c for c in cands if c[2] >= 0.80 * best)
        half1 = chosen_lag // 2
        half2 = chosen_lag - half1
        ac1 = correlation(centered, half1) if half1 >= lo else -1.0
        ac2 = correlation(centered, half2) if (half2 >= lo and half2 != half1) else -1.0
        half, half_ac = (half2, ac2) if ac2 > ac1 else (half1, ac1)
        is_stride = (
            half >= lo and (half_ac >= 0.15 or (chosen_ac >= 0.60 and half_ac >= 0.05))
        ) or (chosen_f / fs > 1.25 and half_ac > 0.0)
        if is_stride:
            hm1 = correlation(centered, max(lo - 1, half - 1))
            hp1 = correlation(centered, min(hi + 1, half + 1))
            step_lag = half + parabolic_offset(hm1, half_ac, hp1)
            conf = 0.5 * (chosen_ac + half_ac) if half_ac > 0 else chosen_ac
        else:
            step_lag = chosen_f
            conf = chosen_ac
        raw.append((step_lag / fs, conf))

    smoothed: list[tuple[float | None, float]] = []
    for i, (period, conf) in enumerate(raw):
        neigh = sorted(
            raw[j][0]
            for j in range(max(0, i - 2), min(len(raw), i + 3))
            if raw[j][0] is not None and raw[j][1] >= 0.22
        )
        if neigh:
            smoothed.append((neigh[len(neigh) // 2], conf))
        else:
            smoothed.append((period, conf))
    return smoothed


@dataclass(frozen=True)
class PedResult:
    steps: int
    duration_seconds: float
    cadence_spm: float
    confidence: float
    qualified_windows: list[tuple[int, float]]
    qualified_window_peaks: list[tuple[int, float, list[float]]] = field(default_factory=list)
    verified_peak_seconds: list[float] = field(default_factory=list)
    inter_step_intervals_s: list[float] = field(default_factory=list)


def estimate_steps_adaptive(
    magnitude: list[float],
    sample_rate_hz: float,
    *,
    gyro_speed_dps: list[float] | None = None,
    gyro_valid: list[bool] | None = None,
    recent_gait_context: bool = False,
    include_trailing_edge: bool = False,
) -> PedResult:
    if (
        not math.isfinite(sample_rate_hz)
        or not (20.0 <= sample_rate_hz <= 200.0)
        or len(magnitude) < max(50, round(sample_rate_hz * 2.5))
        or not all(math.isfinite(v) for v in magnitude)
    ):
        return PedResult(0, 0.0, 0.0, 0.0, [])

    n = len(magnitude)
    duration = n / sample_rate_hz
    fast = centered_mean(magnitude, max(1, round(0.07 * sample_rate_hz)))
    slow = centered_mean(magnitude, max(1, round(0.60 * sample_rate_hz)))
    sig = [a - b for a, b in zip(fast, slow)]
    broad = [m - s for m, s in zip(magnitude, slow)]
    per_sec = estimate_local_periods(sig, sample_rate_hz)

    def period_at(idx: int) -> tuple[float | None, float]:
        if not per_sec:
            return (None, 0.0)
        sec_idx = min(len(per_sec) - 1, max(0, int(idx / sample_rate_hz) - 2))
        if per_sec[sec_idx][0] is not None and per_sec[sec_idx][1] >= 0.20:
            return per_sec[sec_idx]
        return (None, 0.0)

    prefix_sq = [0.0] * (n + 1)
    prefix_brd = [0.0] * (n + 1)
    for i in range(n):
        prefix_sq[i + 1] = prefix_sq[i] + sig[i] * sig[i]
        prefix_brd[i + 1] = prefix_brd[i] + broad[i] * broad[i]

    has_gyro = (
        gyro_speed_dps is not None
        and gyro_valid is not None
        and len(gyro_speed_dps) == n
        and len(gyro_valid) == n
    )
    prefix_g = [0.0] * (n + 1)
    prefix_vg = [0] * (n + 1)
    if has_gyro:
        for i in range(n):
            prefix_g[i + 1] = prefix_g[i] + (gyro_speed_dps[i] if gyro_valid[i] else 0.0)
            prefix_vg[i + 1] = prefix_vg[i] + (1 if gyro_valid[i] else 0)

    half_rms = max(1, round(sample_rate_hz))
    raw_peaks: list[int] = []
    peak_meta: dict[int, tuple[float, float, float | None, float, float, float]] = {}
    for i in range(1, n - 1):
        if sig[i] > sig[i - 1] and sig[i] >= sig[i + 1]:
            lo = max(0, i - half_rms)
            hi = min(n, i + half_rms + 1)
            cnt = hi - lo
            e_sig = (prefix_sq[hi] - prefix_sq[lo]) / cnt
            e_brd = (prefix_brd[hi] - prefix_brd[lo]) / cnt
            rms = math.sqrt(e_sig)
            brd_rms = math.sqrt(e_brd)
            purity = e_sig / e_brd if e_brd > 1e-9 else 0.0
            if rms < 0.034:
                continue
            gmean = None
            if has_gyro:
                vc = prefix_vg[hi] - prefix_vg[lo]
                if vc > 0:
                    gmean = (prefix_g[hi] - prefix_g[lo]) / vc
            is_restricted_pure = (gmean is None or gmean < 12.0) and purity >= 0.45
            amp_abs = 0.034 if is_restricted_pure else 0.040
            amp_rel = 0.36 if is_restricted_pure else 0.40
            if sig[i] < max(amp_abs, amp_rel * rms):
                continue
            l_conf = period_at(i)[1]
            high_impact_run = brd_rms >= 0.25 and l_conf >= 0.40 and purity >= 0.14
            min_pur = 0.24 if (gmean is not None and gmean >= 12.0) else 0.38
            if purity < min_pur and not high_impact_run:
                continue
            raw_peaks.append(i)
            peak_meta[i] = (
                rms,
                purity,
                gmean,
                brd_rms,
                0.038 if is_restricted_pure else 0.045,
                0.38 if is_restricted_pure else 0.45,
            )

    kept: list[int] = []
    for p in sorted(raw_peaks, key=lambda idx: -sig[idx]):
        t_loc = period_at(p)[0]
        md = round(max(0.24, 0.45 * (t_loc if t_loc is not None else 0.72)) * sample_rate_hz)
        conflict = False
        for k in kept:
            tk = period_at(k)[0]
            mdk = round(max(0.24, 0.45 * (tk if tk is not None else 0.72)) * sample_rate_hz)
            if abs(p - k) < max(md, mdk):
                conflict = True
                break
        if not conflict:
            kept.append(p)
    kept.sort()

    max_look = round(1.5 * sample_rate_hz)
    prom_peaks: list[int] = []
    for idx, p in enumerate(kept):
        lb = kept[idx - 1] if idx > 0 else max(0, p - max_look)
        rb = kept[idx + 1] if idx + 1 < len(kept) else min(n - 1, p + max_look)
        prom = sig[p] - max(min(sig[lb : p + 1]), min(sig[p : rb + 1]))
        rms, _, _, _, p_abs, p_rel = peak_meta[p]
        if prom >= max(p_abs, p_rel * rms):
            prom_peaks.append(p)

    peak_times = {
        p: min(duration, max(0.0, (p + parabolic_offset(sig[p - 1], sig[p], sig[p + 1])) / sample_rate_hz))
        for p in prom_peaks
    }

    bouts: list[list[int]] = []
    for p in prom_peaks:
        if bouts and peak_times[p] - peak_times[bouts[-1][-1]] <= 2.2:
            bouts[-1].append(p)
        else:
            bouts.append([p])

    verified: list[int] = []
    prior_gait = recent_gait_context
    prior_end_t = -100.0
    for b in bouts:
        k = len(b)
        has_context = prior_gait or (bool(verified) and peak_times[b[0]] - prior_end_t <= 8.0)
        mean_pur = sum(peak_meta[p][1] for p in b) / k
        mean_brd_rms = sum(peak_meta[p][3] for p in b) / k
        amps = [sig[p] for p in b]
        mean_amp = sum(amps) / k
        amp_cv = (
            math.sqrt(sum((a - mean_amp) ** 2 for a in amps) / k) / mean_amp
            if mean_amp > 0
            else 1.0
        )
        gmeans = [peak_meta[p][2] for p in b if peak_meta[p][2] is not None]
        mean_g = sum(gmeans) / len(gmeans) if gmeans else None
        confs = sorted(period_at(p)[1] for p in b)
        med_conf = confs[k // 2]
        if k >= 2:
            ipis = [peak_times[b[j + 1]] - peak_times[b[j]] for j in range(k - 1)]
            mean_ipi = sum(ipis) / len(ipis)
            sd_ipi = math.sqrt(sum((x - mean_ipi) ** 2 for x in ipis) / len(ipis))
            cv_ipi = sd_ipi / mean_ipi if mean_ipi > 0 else 1.0
        else:
            ipis, cv_ipi = [], 1.0

        qualifies = False
        if k >= 6 and (peak_times[b[-1]] - peak_times[b[0]]) >= 1.4:
            high_run = mean_brd_rms >= 0.25 and med_conf >= 0.40 and cv_ipi <= 0.18
            if mean_g is not None and mean_g >= 12.0:
                qualifies = (mean_pur >= 0.30 or high_run) and (
                    med_conf >= 0.22 or (cv_ipi <= 0.24 and mean_pur >= 0.45)
                )
            else:
                qualifies = (mean_pur >= 0.45 or high_run) and (
                    med_conf >= 0.28 or cv_ipi <= 0.20
                )
        elif k in (4, 5):
            if (
                all(0.25 <= x <= 1.60 for x in ipis)
                and mean_pur >= 0.48
                and cv_ipi <= 0.20
                and amp_cv <= 0.38
                and (
                    has_context
                    or med_conf >= 0.28
                    or (mean_g is not None and mean_g >= 14.0)
                    or (cv_ipi <= 0.14 and amp_cv <= 0.25)
                )
            ):
                qualifies = True
        elif k == 3:
            if all(0.26 <= x <= 1.50 for x in ipis):
                if has_context and mean_pur >= 0.45 and cv_ipi <= 0.22 and amp_cv <= 0.35:
                    qualifies = True
                elif (
                    mean_pur >= 0.58
                    and cv_ipi <= 0.14
                    and amp_cv <= 0.26
                    and (med_conf >= 0.28 or mean_amp >= 0.10)
                ):
                    qualifies = True
        elif k == 2 and has_context:
            if (
                0.30 <= ipis[0] <= 1.25
                and mean_pur >= 0.55
                and amp_cv <= 0.25
                and (peak_times[b[0]] - prior_end_t <= 6.0)
            ):
                qualifies = True

        if qualifies:
            verified.extend(b)
            prior_gait = True
            prior_end_t = peak_times[b[-1]]

    num_secs = max(1, round(n / sample_rate_hz))
    per_sec_counts = [0] * num_secs
    per_sec_peaks: list[list[float]] = [[] for _ in range(num_secs)]
    for p in verified:
        si = min(num_secs - 1, int(p / sample_rate_hz))
        per_sec_counts[si] += 1
        per_sec_peaks[si].append(peak_times[p])

    credit_range = (
        range(0, num_secs)
        if (include_trailing_edge or num_secs != 11)
        else range(2, 10)
    )
    qualified = [(s, float(per_sec_counts[s])) for s in credit_range if per_sec_counts[s] > 0]
    qualified_peaks = [
        (s, float(per_sec_counts[s]), per_sec_peaks[s])
        for s in credit_range
        if per_sec_counts[s] > 0
    ]

    verified_times = [peak_times[p] for p in verified]
    within_ipis = [
        verified_times[j + 1] - verified_times[j]
        for j in range(len(verified_times) - 1)
        if 0.24 <= verified_times[j + 1] - verified_times[j] <= 2.0
    ]
    cadence = robust_cadence_spm(within_ipis)
    conf_sum = sum(max(0.0, min(1.0, period_at(p)[1])) for p in verified)
    conf = min(1.0, max(0.0, conf_sum / len(verified))) if verified else 0.0
    return PedResult(
        steps=len(verified),
        duration_seconds=duration,
        cadence_spm=cadence,
        confidence=conf,
        qualified_windows=qualified,
        qualified_window_peaks=qualified_peaks,
        verified_peak_seconds=verified_times,
        inter_step_intervals_s=within_ipis,
    )


class LiveWorkoutStepAccumulatorPy:
    """Exact Python mirror of Swift `LiveWorkoutStepAccumulator` with `finalize()`."""

    def __init__(self) -> None:
        self.last_block: tuple[int, int, int, int] | None = None
        self.high_water_unix: int | None = None
        self.magnitude: list[float] = []
        self.gyro_speed: list[float] = []
        self.gyro_valid: list[bool] = []
        self.block_sample_counts: list[int] = []
        self.receipt_times: list[float] = []
        self.total = 0.0
        self.last_credited_end: int | None = None
        self.last_accepted_peak_unix: float | None = None
        self.recent_ipis: list[float] = []
        self.gait_observed_seconds = 0
        self.credited_leading_edge_for_run = False

    def interrupt(self) -> None:
        self.magnitude.clear()
        self.gyro_speed.clear()
        self.gyro_valid.clear()
        self.block_sample_counts.clear()
        self.receipt_times.clear()
        self.credited_leading_edge_for_run = False

    def reconnect(self) -> None:
        self.interrupt()
        self.last_block = None

    @property
    def exact_session_cadence_spm(self) -> float | None:
        if len(self.recent_ipis) < 2:
            return None
        spm = robust_cadence_spm(self.recent_ipis)
        return spm if 35.0 <= spm <= 240.0 else None

    @property
    def session_cadence_spm(self) -> int | None:
        val = self.exact_session_cadence_spm
        return round(val) if val is not None else None

    def _credit(self, windows: list[tuple[int, float, list[float]]], end_unix: int, buffer_secs: int) -> None:
        max_idx = max(0, buffer_secs - 1)
        valid_secs = range(2, 11) if buffer_secs == 11 else range(0, max_idx + 1)
        buf_start = end_unix - max_idx
        for sec_idx, steps, rel_peaks in sorted(windows, key=lambda w: w[0]):
            if sec_idx not in valid_secs or steps <= 0:
                continue
            age = max_idx - sec_idx
            sec_unix = end_unix - age
            if self.last_credited_end is not None and sec_unix <= self.last_credited_end:
                continue
            self.last_credited_end = sec_unix
            self.total += steps
            self.gait_observed_seconds += 1
            for rp in rel_peaks:
                abs_t = buf_start + rp
                if self.last_accepted_peak_unix is not None:
                    if abs_t - self.last_accepted_peak_unix < 0.20:
                        continue
                    dt = abs_t - self.last_accepted_peak_unix
                    if 0.24 <= dt <= 2.0:
                        if len(self.recent_ipis) >= 512:
                            self.recent_ipis.pop(0)
                        self.recent_ipis.append(dt)
                self.last_accepted_peak_unix = abs_t

    def ingest(
        self,
        *,
        unix: int,
        record_index: int,
        subsec_q15: int,
        accel_g: list[tuple[float, float, float]],
        gyro_dps: list[tuple[float, float, float]],
        timestamp_s: float,
    ) -> tuple[int, float | None] | None:
        ac = len(accel_g)
        if not (95 <= ac <= 100):
            self.interrupt()
            return None
        if self.high_water_unix is not None and unix <= self.high_water_unix:
            return None
        if self.last_block is not None:
            pu, pr, ps, pc = self.last_block
            sdelta = abs(subsec_q15 - ps)
            allowed = pc < 100 and sdelta <= 655
            if unix - pu != 1 or record_index != ((pr + 1) & 0xFFFFFFFF) or (subsec_q15 != ps and not allowed):
                self.interrupt()
        self.high_water_unix = unix
        self.last_block = (unix, record_index, subsec_q15, ac)
        has_g = len(gyro_dps) == ac
        for idx, (x, y, z) in enumerate(accel_g):
            self.magnitude.append(math.sqrt(x * x + y * y + z * z))
            if has_g:
                gx, gy, gz = gyro_dps[idx]
                if is_valid_gyro_sample(gx, gy, gz):
                    self.gyro_speed.append(math.sqrt(gx * gx + gy * gy + gz * gz))
                    self.gyro_valid.append(True)
                else:
                    self.gyro_speed.append(0.0)
                    self.gyro_valid.append(False)
            else:
                self.gyro_speed.append(0.0)
                self.gyro_valid.append(False)
        self.block_sample_counts.append(ac)
        self.receipt_times.append(timestamp_s)
        if len(self.receipt_times) > 11:
            self.receipt_times.pop(0)
        while len(self.block_sample_counts) > 11:
            dc = self.block_sample_counts.pop(0)
            del self.magnitude[:dc]
            del self.gyro_speed[:dc]
            del self.gyro_valid[:dc]
        if len(self.block_sample_counts) < 11:
            return None
        span = self.receipt_times[-1] - self.receipt_times[0]
        if span <= 0 or not (50.0 <= 1000.0 / span <= 200.0):
            self.interrupt()
            return None
        fs = len(self.magnitude) / 11.0
        buf_start = unix - 10
        ctx = self.last_accepted_peak_unix is not None and (buf_start - self.last_accepted_peak_unix <= 8.0)
        res = estimate_steps_adaptive(
            self.magnitude,
            fs,
            gyro_speed_dps=self.gyro_speed,
            gyro_valid=self.gyro_valid,
            recent_gait_context=ctx,
            include_trailing_edge=False,
        )
        if not self.credited_leading_edge_for_run:
            prior_credited = self.last_credited_end
            for rp in res.verified_peak_seconds:
                if rp >= 2.0:
                    break
                sec_unix = buf_start + min(1, max(0, int(math.floor(rp))))
                if prior_credited is not None and sec_unix <= prior_credited:
                    continue
                abs_t = buf_start + rp
                if self.last_accepted_peak_unix is not None:
                    if abs_t - self.last_accepted_peak_unix < 0.20:
                        continue
                    dt = abs_t - self.last_accepted_peak_unix
                    if 0.24 <= dt <= 2.0:
                        if len(self.recent_ipis) >= 512:
                            self.recent_ipis.pop(0)
                        self.recent_ipis.append(dt)
                self.last_accepted_peak_unix = abs_t
                self.total += 1.0
            self.credited_leading_edge_for_run = True
        self._credit(res.qualified_window_peaks, unix, 11)
        return round(self.total), self.exact_session_cadence_spm

    def finalize(self) -> tuple[int, float | None]:
        if len(self.block_sample_counts) >= 3 and self.last_block is not None:
            num_secs = len(self.block_sample_counts)
            end_unix = self.last_block[0]
            fs = len(self.magnitude) / num_secs
            buf_start = end_unix - (num_secs - 1)
            ctx = self.last_accepted_peak_unix is not None and (buf_start - self.last_accepted_peak_unix <= 8.0)
            res = estimate_steps_adaptive(
                self.magnitude,
                fs,
                gyro_speed_dps=self.gyro_speed,
                gyro_valid=self.gyro_valid,
                recent_gait_context=ctx,
                include_trailing_edge=True,
            )
            self._credit(res.qualified_window_peaks, end_unix, num_secs)
        self.interrupt()
        return round(self.total), self.exact_session_cadence_spm


@dataclass(frozen=True)
class ActivitySummaryV2:
    movement_class: str  # "stationary", "non_gait_hand_motion", "walking", "running", "uncertain"
    hr_confirmation: str  # "unavailable", "not_elevated", "confirmed"
    duration_seconds: float
    active_motion_seconds: int
    periodic_gait_seconds: int
    estimated_steps: int
    median_cadence_spm: float | None
    ipi_cv: float | None
    mean_dynamic_rms_g: float
    mean_gyro_speed_dps: float
    classification_confidence: float
    vertical_rms_g: float
    jerk_rms_g: float
    peak_impact_g: float
    unload_fraction: float
    mean_run_score: float


def _ramp(x: float, lo: float, hi: float) -> float:
    return min(1.0, max(0.0, (x - lo) / (hi - lo))) if hi > lo else 0.0


def classify_activity_v2(
    *,
    accel_blocks_g: list[list[tuple[float, float, float]]],
    gyro_blocks_dps: list[list[tuple[float, float, float]]],
    unix_list: list[int],
    live_hr_bpm: dict[int, int] | None = None,
    baseline_hr_bpm: float | None = None,
) -> ActivitySummaryV2:
    if not accel_blocks_g or len(accel_blocks_g) != len(unix_list):
        return ActivitySummaryV2("stationary", "unavailable", 0.0, 0, 0, 0, None, None, 0.0, 0.0, 0.95, 0.0, 0.0, 0.0, 0.0, 0.0)

    order = sorted(range(len(unix_list)), key=lambda idx: unix_list[idx])
    ax: list[float] = []
    ay: list[float] = []
    az: list[float] = []
    mag: list[float] = []
    gsp: list[float] = []
    gval: list[bool] = []
    block_counts: list[int] = []
    ordered_unix: list[int] = []

    for idx in order:
        ab = accel_blocks_g[idx]
        if not (95 <= len(ab) <= 100):
            continue
        gb = gyro_blocks_dps[idx] if idx < len(gyro_blocks_dps) else []
        has_g = len(gb) == len(ab)
        block_counts.append(len(ab))
        ordered_unix.append(unix_list[idx])
        for j, (x, y, z) in enumerate(ab):
            ax.append(x)
            ay.append(y)
            az.append(z)
            mag.append(math.sqrt(x * x + y * y + z * z))
            if has_g:
                vx, vy, vz = gb[j]
                if is_valid_gyro_sample(vx, vy, vz):
                    gsp.append(math.sqrt(vx * vx + vy * vy + vz * vz))
                    gval.append(True)
                else:
                    gsp.append(0.0)
                    gval.append(False)
            else:
                gsp.append(0.0)
                gval.append(False)

    if not mag:
        return ActivitySummaryV2("stationary", "unavailable", 0.0, 0, 0, 0, None, None, 0.0, 0.0, 0.95, 0.0, 0.0, 0.0, 0.0, 0.0)

    n = len(mag)
    fs = n / len(ordered_unix)
    half_slow = max(1, round(0.60 * fs))
    sx = centered_mean(ax, half_slow)
    sy = centered_mean(ay, half_slow)
    sz = centered_mean(az, half_slow)
    sm = centered_mean(mag, half_slow)
    fm = centered_mean(mag, max(1, round(0.07 * fs)))
    sig = [f - s for f, s in zip(fm, sm)]
    broad = [m - s for m, s in zip(mag, sm)]

    vert = [0.0] * n
    jerk = [0.0] * n
    for i in range(n):
        gn = math.sqrt(sx[i] * sx[i] + sy[i] * sy[i] + sz[i] * sz[i])
        if gn > 1e-6:
            vert[i] = ((ax[i] - sx[i]) * sx[i] + (ay[i] - sy[i]) * sy[i] + (az[i] - sz[i]) * sz[i]) / gn
        if i > 0:
            jx = (ax[i] - ax[i - 1]) * fs
            jy = (ay[i] - ay[i - 1]) * fs
            jz = (az[i] - az[i - 1]) * fs
            jerk[i] = math.sqrt(jx * jx + jy * jy + jz * jz)

    per_sec = estimate_local_periods(sig, fs)
    active_secs = 0
    rms_vals: list[float] = []
    g_means: list[float] = []
    offset = 0
    for ac in block_counts:
        sq = sum(sig[j] * sig[j] for j in range(offset, offset + ac))
        rms = math.sqrt(sq / ac)
        rms_vals.append(rms)
        gs = [gsp[j] for j in range(offset, offset + ac) if gval[j]]
        if gs:
            g_means.append(sum(gs) / len(gs))
        if rms >= 0.035:
            active_secs += 1
        offset += ac

    periodic_secs = sum(1 for p, c in per_sec if p is not None and c >= 0.25)
    ped = estimate_steps_adaptive(mag, fs, gyro_speed_dps=gsp, gyro_valid=gval)
    ipis = ped.inter_step_intervals_s
    ipi_cv = None
    if len(ipis) >= 2:
        mu = sum(ipis) / len(ipis)
        ipi_cv = math.sqrt(sum((x - mu) ** 2 for x in ipis) / len(ipis)) / mu if mu > 0 else None
    median_cad = ped.cadence_spm if ped.cadence_spm > 0 else None

    hr_conf = "unavailable"
    hr_delta = 0.0
    if live_hr_bpm:
        paired = [live_hr_bpm[u] for u in ordered_unix if u in live_hr_bpm and 35 <= live_hr_bpm[u] <= 220]
        if len(paired) >= max(3, len(ordered_unix) // 4):
            base = baseline_hr_bpm if baseline_hr_bpm is not None else 75.0
            floor = max(100.0, base + 20.0)
            elev = sum(1 for h in paired if h >= floor)
            hr_conf = "confirmed" if elev / len(paired) >= 0.5 else "not_elevated"
            mean_h = sum(paired) / len(paired)
            if mean_h >= base + 55.0 or mean_h >= 152.0:
                hr_delta = 0.10
            elif mean_h < floor:
                hr_delta = -0.08

    peaks_t = ped.verified_peak_seconds
    win_scores: list[float] = []
    verts: list[float] = []
    jerks: list[float] = []
    peaks95: list[float] = []
    unloads: list[float] = []
    if peaks_t:
        dur_s = int(n / fs)
        for ws in range(0, max(0, dur_s - 2) + 1):
            lo_t, hi_t = float(ws), float(ws) + 2.0
            if not any(lo_t <= pt < hi_t for pt in peaks_t):
                continue
            i0 = max(0, int(lo_t * fs))
            i1 = min(n, int(hi_t * fs))
            if i1 <= i0 + 10:
                continue
            cnt = i1 - i0
            dyn_rms = math.sqrt(sum(broad[k] * broad[k] for k in range(i0, i1)) / cnt)
            v_rms = math.sqrt(sum(vert[k] * vert[k] for k in range(i0, i1)) / cnt)
            j_rms = math.sqrt(sum(jerk[k] * jerk[k] for k in range(max(1, i0), i1)) / max(1, cnt - 1))
            devs = sorted(abs(mag[k] - 1.0) for k in range(i0, i1))
            p95 = devs[min(len(devs) - 1, int(0.95 * cnt))]
            unld = sum(1 for k in range(i0, i1) if mag[k] < 0.72) / cnt
            wipis = [
                peaks_t[j + 1] - peaks_t[j]
                for j in range(len(peaks_t) - 1)
                if (lo_t - 0.5) <= peaks_t[j] <= (hi_t + 0.5) and 0.24 <= peaks_t[j + 1] - peaks_t[j] <= 2.0
            ]
            lcad = robust_cadence_spm(wipis) if wipis else ped.cadence_spm
            p_bio = (
                0.24 * _ramp(dyn_rms, 0.24, 0.42)
                + 0.20 * _ramp(v_rms, 0.22, 0.42)
                + 0.22 * _ramp(j_rms, 7.0, 15.0)
                + 0.14 * _ramp(p95, 0.72, 1.25)
                + 0.20 * _ramp(unld, 0.06, 0.16)
            )
            p_run = min(1.0, max(0.0, 0.85 * p_bio + 0.15 * _ramp(lcad, 125.0, 178.0) + hr_delta))
            win_scores.append(p_run)
            verts.append(v_rms); jerks.append(j_rms); peaks95.append(p95); unloads.append(unld)

    hyst_state: str | None = None
    hi_s = 0
    lo_s = 0
    hyst_votes: list[str] = []
    for pr in win_scores:
        if hyst_state is None:
            hyst_state = "running" if pr >= 0.60 else ("walking" if pr <= 0.38 else "uncertain")
        elif hyst_state == "walking":
            if pr >= 0.60:
                hi_s += 1
                if hi_s >= 3:
                    hyst_state = "running"; hi_s = 0
            else:
                hi_s = 0
        elif hyst_state == "running":
            if pr <= 0.38:
                lo_s += 1
                if lo_s >= 3:
                    hyst_state = "walking"; lo_s = 0
            else:
                lo_s = 0
        else:
            if pr >= 0.60:
                hi_s += 1; lo_s = 0
                if hi_s >= 2:
                    hyst_state = "running"; hi_s = 0
            elif pr <= 0.38:
                lo_s += 1; hi_s = 0
                if lo_s >= 2:
                    hyst_state = "walking"; lo_s = 0
            else:
                hi_s = 0; lo_s = 0
        hyst_votes.append(hyst_state)

    mean_gyro = sum(g_means) / len(g_means) if g_means else 0.0
    mean_run_score = sum(win_scores) / len(win_scores) if win_scores else 0.0
    if active_secs == 0 or (active_secs / len(ordered_unix) < 0.10 and mean_gyro < 10.0 and ped.steps == 0):
        mclass, cconf = "stationary", 0.95
    elif ped.steps >= 2 and hyst_votes:
        rf = hyst_votes.count("running") / len(hyst_votes)
        wf = hyst_votes.count("walking") / len(hyst_votes)
        if rf >= 0.60 and mean_run_score >= 0.56:
            mclass = "running"
            cconf = min(0.98, 0.55 + (mean_run_score - 0.50) * 0.90)
        elif wf >= 0.60 and mean_run_score <= 0.42:
            mclass = "walking"
            cconf = min(0.98, 0.55 + (0.50 - mean_run_score) * 0.90)
        else:
            mclass = "uncertain"
            cconf = max(0.30, min(0.54, 0.55 - abs(mean_run_score - 0.50)))
    elif ped.steps >= 2:
        mclass, cconf = "walking", 0.65
    else:
        mclass, cconf = "non_gait_hand_motion", 0.85

    return ActivitySummaryV2(
        movement_class=mclass,
        hr_confirmation=hr_conf,
        duration_seconds=float(len(ordered_unix)),
        active_motion_seconds=active_secs,
        periodic_gait_seconds=periodic_secs,
        estimated_steps=ped.steps,
        median_cadence_spm=median_cad,
        ipi_cv=ipi_cv,
        mean_dynamic_rms_g=sum(rms_vals) / len(rms_vals) if rms_vals else 0.0,
        mean_gyro_speed_dps=mean_gyro,
        classification_confidence=cconf,
        vertical_rms_g=sum(verts) / len(verts) if verts else 0.0,
        jerk_rms_g=sum(jerks) / len(jerks) if jerks else 0.0,
        peak_impact_g=sum(peaks95) / len(peaks95) if peaks95 else 0.0,
        unload_fraction=sum(unloads) / len(unloads) if unloads else 0.0,
        mean_run_score=mean_run_score,
    )


@dataclass(frozen=True)
class Event124OpaqueRecord:
    """Raw structural view of event 0x7C (124) without invented semantics."""

    seq: int
    event_id: int
    byte3: int
    unix: int
    opaque_u32_8: int
    opaque_bytes_12_16: bytes
    opaque_u32_16: int
    opaque_f32_20: float


def decode_event_124_opaque(inner: bytes) -> Event124OpaqueRecord | None:
    if len(inner) < 24 or inner[0] != 0x30 or inner[2] != 124:
        return None
    return Event124OpaqueRecord(
        seq=inner[1],
        event_id=inner[2],
        byte3=inner[3],
        unix=struct.unpack_from("<I", inner, 4)[0],
        opaque_u32_8=struct.unpack_from("<I", inner, 8)[0],
        opaque_bytes_12_16=inner[12:16],
        opaque_u32_16=struct.unpack_from("<I", inner, 16)[0],
        opaque_f32_20=struct.unpack_from("<f", inner, 20)[0],
    )
