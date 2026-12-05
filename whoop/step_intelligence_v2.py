"""Step Intelligence & Automatic Activity Accuracy V2 (Python parity & shadow research).

Matches `ios/Strap/Analysis/LiveGaitPedometer.swift` and
`ios/Strap/Analysis/StepActivityIntelligenceV2.swift` in pure Python stdlib
so all six CI protocol-test environments execute without third-party dependencies.
"""

from __future__ import annotations

import math
import operator
import struct
from dataclasses import dataclass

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
    block = max(1, round(sample_rate_hz / 50.0))
    fs = sample_rate_hz / block
    downsampled = [
        sum(signal[s : s + block]) / block
        for s in range(0, len(signal) - block + 1, block)
    ]
    win = int(4.0 * fs)
    hop = max(1, round(fs))
    if len(downsampled) < win:
        return []

    raw: list[tuple[float | None, float]] = []
    for start in range(0, len(downsampled) - win + 1, hop):
        sl = downsampled[start : start + win]
        mean = sum(sl) / len(sl)
        centered = [v - mean for v in sl]
        sd = math.sqrt(sum(v * v for v in centered) / len(centered))
        if sd < 0.03:
            raw.append((None, 0.0))
            continue
        lo = max(2, int(0.28 * fs))
        hi = min(int(1.40 * fs), len(centered) - int(0.4 * fs) - 1)
        if hi <= lo + 2:
            raw.append((None, 0.0))
            continue
        ac = [correlation(centered, lag) for lag in range(lo - 1, hi + 2)]
        cands = [
            (lag, ac[lag - lo + 1])
            for lag in range(lo, hi + 1)
            if ac[lag - lo + 1] >= ac[lag - lo]
            and ac[lag - lo + 1] >= ac[lag - lo + 2]
            and ac[lag - lo + 1] > 0.20
        ]
        if not cands:
            raw.append((None, 0.0))
            continue
        best = max(c[1] for c in cands)
        chosen = next(c for c in cands if c[1] >= 0.80 * best)
        half = chosen[0] // 2
        half_ac = correlation(centered, half) if half >= lo else -1.0
        is_stride = (half >= lo and half_ac >= 0.15) or (
            chosen[0] / fs > 1.25 and half_ac > 0.0
        )
        step_lag = chosen[0] / 2.0 if is_stride else float(chosen[0])
        conf = min(chosen[1], half_ac) if (is_stride and half_ac > 0) else chosen[1]
        raw.append((step_lag / fs, conf))

    smoothed: list[tuple[float | None, float]] = []
    for i, (period, conf) in enumerate(raw):
        neigh = sorted(
            raw[j][0]
            for j in range(max(0, i - 2), min(len(raw), i + 3))
            if raw[j][0] is not None and raw[j][1] >= 0.25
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


def estimate_steps_adaptive(
    magnitude: list[float],
    sample_rate_hz: float,
    *,
    gyro_speed_dps: list[float] | None = None,
    gyro_valid: list[bool] | None = None,
) -> PedResult:
    if (
        not math.isfinite(sample_rate_hz)
        or not (20.0 <= sample_rate_hz <= 200.0)
        or len(magnitude) < int(sample_rate_hz * 4)
        or not all(math.isfinite(v) for v in magnitude)
    ):
        return PedResult(0, 0.0, 0.0, 0.0, [])

    n = len(magnitude)
    duration = n / sample_rate_hz
    fast = centered_mean(magnitude, max(1, round(0.07 * sample_rate_hz)))
    slow = centered_mean(magnitude, max(1, round(0.60 * sample_rate_hz)))
    sig = [a - b for a, b in zip(fast, slow)]
    per_sec = estimate_local_periods(sig, sample_rate_hz)

    def period_at(idx: int) -> tuple[float | None, float]:
        if not per_sec:
            return (None, 0.0)
        sec_idx = min(len(per_sec) - 1, max(0, int(idx / sample_rate_hz) - 2))
        if per_sec[sec_idx][0] is not None and per_sec[sec_idx][1] >= 0.20:
            return per_sec[sec_idx]
        return (None, 0.0)

    prefix_sq = [0.0] * (n + 1)
    for i, v in enumerate(sig):
        prefix_sq[i + 1] = prefix_sq[i] + v * v

    use_gyro = (
        gyro_speed_dps is not None
        and gyro_valid is not None
        and len(gyro_speed_dps) == n
        and len(gyro_valid) == n
        and any(gyro_valid[i] and gyro_speed_dps[i] > 0 for i in range(n))
    )
    prefix_g = [0.0] * (n + 1)
    prefix_vg = [0] * (n + 1)
    if use_gyro:
        for i in range(n):
            prefix_g[i + 1] = prefix_g[i] + (gyro_speed_dps[i] if gyro_valid[i] else 0.0)
            prefix_vg[i + 1] = prefix_vg[i] + (1 if gyro_valid[i] else 0)

    half_rms = max(1, round(sample_rate_hz))
    raw_peaks: list[int] = []
    for i in range(1, n - 1):
        if sig[i] > sig[i - 1] and sig[i] >= sig[i + 1]:
            lo = max(0, i - half_rms)
            hi = min(n, i + half_rms + 1)
            rms = math.sqrt((prefix_sq[hi] - prefix_sq[lo]) / (hi - lo))
            if rms < 0.035 or sig[i] < max(0.04, 0.40 * rms):
                continue
            if use_gyro:
                vc = prefix_vg[hi] - prefix_vg[lo]
                if vc > 0 and (prefix_g[hi] - prefix_g[lo]) / vc < 12.0:
                    continue
            raw_peaks.append(i)

    kept: list[int] = []
    for p in sorted(raw_peaks, key=lambda idx: -sig[idx]):
        t_loc = period_at(p)[0]
        md = round(max(0.28, 0.45 * (t_loc if t_loc is not None else 0.72)) * sample_rate_hz)
        conflict = False
        for k in kept:
            tk = period_at(k)[0]
            mdk = round(max(0.28, 0.45 * (tk if tk is not None else 0.72)) * sample_rate_hz)
            if abs(p - k) < max(md, mdk):
                conflict = True
                break
        if not conflict:
            kept.append(p)
    kept.sort()

    max_look = round(1.2 * sample_rate_hz)
    prom_peaks: list[int] = []
    for idx, p in enumerate(kept):
        lb = kept[idx - 1] if idx > 0 else max(0, p - max_look)
        rb = kept[idx + 1] if idx + 1 < len(kept) else min(n - 1, p + max_look)
        prom = sig[p] - max(min(sig[lb : p + 1]), min(sig[p : rb + 1]))
        lo = max(0, p - half_rms)
        hi = min(n, p + half_rms + 1)
        rms = math.sqrt((prefix_sq[hi] - prefix_sq[lo]) / (hi - lo))
        if prom >= max(0.045, 0.45 * rms):
            prom_peaks.append(p)

    bouts: list[list[int]] = []
    for p in prom_peaks:
        if bouts and (p - bouts[-1][-1]) / sample_rate_hz <= 2.2:
            bouts[-1].append(p)
        else:
            bouts.append([p])

    verified: list[int] = []
    for b in bouts:
        if len(b) < 6 or (b[-1] - b[0]) / sample_rate_hz < 3.5:
            continue
        confs = sorted(period_at(p)[1] for p in b)
        med_conf = confs[len(confs) // 2]
        ipis = [(b[i + 1] - b[i]) / sample_rate_hz for i in range(len(b) - 1)]
        mean_ipi = sum(ipis) / len(ipis)
        sd_ipi = math.sqrt(sum((x - mean_ipi) ** 2 for x in ipis) / len(ipis))
        cv_ipi = sd_ipi / mean_ipi if mean_ipi > 0 else 1.0
        if med_conf >= 0.22 or cv_ipi <= 0.30:
            verified.extend(b)

    num_secs = max(1, round(n / sample_rate_hz))
    per_sec_counts = [0] * num_secs
    for p in verified:
        per_sec_counts[min(num_secs - 1, int(p / sample_rate_hz))] += 1

    credit_range = range(2, 10) if num_secs == 11 else range(0, num_secs)
    qualified = [(s, float(per_sec_counts[s])) for s in credit_range if per_sec_counts[s] > 0]
    steps = len(verified)
    conf_sum = sum(max(0.0, min(1.0, period_at(p)[1])) for p in verified)
    conf = min(1.0, max(0.0, conf_sum / steps)) if steps else 0.0
    return PedResult(
        steps=steps,
        duration_seconds=duration,
        cadence_spm=steps * 60.0 / duration if duration > 0 else 0.0,
        confidence=conf,
        qualified_windows=qualified,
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
