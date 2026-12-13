"""Independent, quality-gated shadow cardiac & training analytics (Python parity).

Mirrors `ios/Strap/Analysis/CardiacTrainingShadow.swift`:
  1. Baevsky Stress Index (Baevsky & Berseneva 2008; Kubios HRV convention)
  2. Post-Workout Heart-Rate Recovery HRR-60 / HRR-120 (Cole et al. 1999, NEJM)
  3. Banister / Coggan CTL-ATL-TSB training load (Banister 1975; Coggan 2003)

Shadow/research-only: does not modify production HRV, RHR, Recovery, or StressEngineV3.
"""

from __future__ import annotations

from dataclasses import dataclass
import math
import statistics


@dataclass(frozen=True)
class BaevskyStressResult:
    stress_index: float
    sqrt_stress_index: float
    mode_seconds: float
    mode_amplitude_pct: float
    range_seconds: float
    clean_beats: int


@dataclass(frozen=True)
class HeartRateRecoveryResult:
    peak_hr: float
    hrr60_bpm: float
    hrr120_bpm: float | None
    observed_seconds_60: int


@dataclass(frozen=True)
class TrainingLoadPoint:
    date_key: str
    daily_load: float
    ctl: float
    atl: float
    tsb: float


def baevsky_stress_index(rr_intervals_ms: list[float]) -> BaevskyStressResult | None:
    clean = [float(x) for x in rr_intervals_ms if math.isfinite(x) and 300.0 <= x <= 2000.0]
    if len(clean) < 60:
        return None
    range_s = (max(clean) - min(clean)) / 1000.0
    if range_s < 0.02:
        return None

    bin_width_ms = 50.0
    bins: dict[int, int] = {}
    for rr in clean:
        b = int(math.floor(rr / bin_width_ms))
        bins[b] = bins.get(b, 0) + 1
    mode_bin, mode_count = max(bins.items(), key=lambda kv: (kv[1], -kv[0]))
    mode_s = (mode_bin * bin_width_ms + bin_width_ms / 2.0) / 1000.0
    if mode_s <= 0:
        return None
    amo_pct = 100.0 * mode_count / len(clean)
    si = amo_pct / (2.0 * mode_s * range_s)
    if not math.isfinite(si) or si <= 0:
        return None
    return BaevskyStressResult(
        stress_index=round(si, 2),
        sqrt_stress_index=round(math.sqrt(si), 2),
        mode_seconds=round(mode_s, 3),
        mode_amplitude_pct=round(amo_pct, 2),
        range_seconds=round(range_s, 3),
        clean_beats=len(clean),
    )


def heart_rate_recovery(
    peak_hr: float,
    post_workout_hr: list[tuple[int, int]],
    workout_end_unix: int,
) -> HeartRateRecoveryResult | None:
    if not math.isfinite(peak_hr) or not (90.0 <= peak_hr <= 230.0):
        return None
    by_offset: dict[int, int] = {}
    for unix, bpm in post_workout_hr:
        offset = unix - workout_end_unix
        if 0 <= offset <= 130 and 35 <= bpm <= 230 and offset not in by_offset:
            by_offset[offset] = bpm
    first_min_cnt = sum(1 for t in range(1, 61) if t in by_offset)
    if first_min_cnt < 45:
        return None
    at60 = [float(by_offset[t]) for t in range(55, 66) if t in by_offset]
    if len(at60) < 5:
        return None
    drop60 = peak_hr - statistics.median(at60)
    if not math.isfinite(drop60) or drop60 < 0:
        return None

    second_min_cnt = sum(1 for t in range(61, 121) if t in by_offset)
    at120 = [float(by_offset[t]) for t in range(115, 126) if t in by_offset]
    drop120 = max(0.0, peak_hr - statistics.median(at120)) if (second_min_cnt >= 45 and len(at120) >= 5) else None
    return HeartRateRecoveryResult(
        peak_hr=round(peak_hr, 1),
        hrr60_bpm=round(drop60, 1),
        hrr120_bpm=round(drop120, 1) if drop120 is not None else None,
        observed_seconds_60=first_min_cnt,
    )


def training_load(
    daily_loads: list[tuple[str, float | None]],
    ctl_days: float = 42.0,
    atl_days: float = 7.0,
) -> list[TrainingLoadPoint]:
    observed = sum(1 for _, v in daily_loads if v is not None and math.isfinite(v) and v >= 0)
    if observed < 7 or ctl_days <= 0 or atl_days <= 0:
        return []
    alpha_ctl = 1.0 - math.exp(-1.0 / ctl_days)
    alpha_atl = 1.0 - math.exp(-1.0 / atl_days)
    ctl = 0.0
    atl = 0.0
    out: list[TrainingLoadPoint] = []
    for dk, raw in sorted(daily_loads, key=lambda x: x[0]):
        load = float(raw) if (raw is not None and math.isfinite(raw) and raw >= 0) else 0.0
        ctl += alpha_ctl * (load - ctl)
        atl += alpha_atl * (load - atl)
        out.append(
            TrainingLoadPoint(
                date_key=dk,
                daily_load=round(load, 2),
                ctl=round(ctl, 2),
                atl=round(atl, 2),
                tsb=round(ctl - atl, 2),
            )
        )
    return out
