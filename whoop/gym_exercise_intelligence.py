"""Gym exercise classification, repetition counting, and set/rest segmentation.

Clean-room causal kinematic engine over R21 (100 Hz 6-DOF IMU) or R22 Tag-6 (25 Hz accel fallback).
Supports Shoulder Press, Chest Press, Bench Press, Squat, Bicep Curl, and explicit Unknown rejection.
"""

from __future__ import annotations

from dataclasses import dataclass
from enum import Enum
import math
import statistics
from typing import Sequence


class ExerciseKind(str, Enum):
    SHOULDER_PRESS = "shoulder_press"
    CHEST_PRESS = "chest_press"
    BENCH_PRESS = "bench_press"
    SQUAT = "squat"
    BICEP_CURL = "bicep_curl"
    UNKNOWN = "unknown"


@dataclass(frozen=True)
class ExerciseSetSegment:
    start_unix: float
    end_unix: float
    exercise: ExerciseKind
    rep_count: int
    confidence: float
    source: str


@dataclass(frozen=True)
class RestSegment:
    start_unix: float
    end_unix: float
    duration_seconds: float


@dataclass(frozen=True)
class GymWorkoutSummary:
    sets: list[ExerciseSetSegment]
    rests: list[RestSegment]
    total_reps: int


# Normalized gravity-posture + dynamic-axis + gyro-energy prototypes:
# [|mean_gx|, |mean_gy|, |mean_gz|, dyn_x_frac, dyn_y_frac, dyn_z_frac, gyro_norm]
_PROTOTYPES: dict[ExerciseKind, tuple[float, ...]] = {
    ExerciseKind.SHOULDER_PRESS: (0.16, 0.90, 0.25, 0.02, 0.96, 0.02, 0.16),
    ExerciseKind.CHEST_PRESS:    (0.25, 0.85, 0.35, 0.02, 0.02, 0.96, 0.16),
    ExerciseKind.BENCH_PRESS:    (0.16, 0.22, 0.92, 0.02, 0.02, 0.96, 0.15),
    ExerciseKind.SQUAT:          (0.20, 0.92, 0.20, 0.02, 0.90, 0.08, 0.06),
    ExerciseKind.BICEP_CURL:     (0.18, 0.55, 0.72, 0.02, 0.49, 0.49, 0.92),
}


def _cosine_sim(a: Sequence[float], b: Sequence[float]) -> float:
    dot = sum(x * y for x, y in zip(a, b))
    na = math.sqrt(sum(x * x for x in a))
    nb = math.sqrt(sum(y * y for y in b))
    return dot / (na * nb) if na > 1e-9 and nb > 1e-9 else 0.0


def classify_exercise_window(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    min_dynamic_g: float = 0.06,
) -> tuple[ExerciseKind, float]:
    """Classify one active gym set window with explicit unknown-activity rejection."""
    n = min(len(ax), len(ay), len(az))
    if n < 20:
        return ExerciseKind.UNKNOWN, 0.0

    mx, my, mz = statistics.fmean(ax[:n]), statistics.fmean(ay[:n]), statistics.fmean(az[:n])
    vx = statistics.fmean((ax[i] - mx) ** 2 for i in range(n))
    vy = statistics.fmean((ay[i] - my) ** 2 for i in range(n))
    vz = statistics.fmean((az[i] - mz) ** 2 for i in range(n))
    vtot = vx + vy + vz
    if math.sqrt(vtot) < min_dynamic_g:
        return ExerciseKind.UNKNOWN, 0.0

    gnorm = 0.0
    if gx_dps and gy_dps and gz_dps:
        m = min(n, len(gx_dps), len(gy_dps), len(gz_dps))
        grms = math.sqrt(statistics.fmean(gx_dps[i] ** 2 + gy_dps[i] ** 2 + gz_dps[i] ** 2 for i in range(m)))
        gnorm = min(1.0, grms / 140.0)

    # Disambiguate Squat vs Shoulder Press by vertical peak swing amplitude + gyro
    if gy_dps is None and gnorm == 0.0 and vtot < 0.03:
        gnorm = 0.08

    vec = (
        min(1.0, abs(mx)),
        min(1.0, abs(my)),
        min(1.0, abs(mz)),
        vx / vtot,
        vy / vtot,
        vz / vtot,
        gnorm,
    )

    scored = sorted(
        ((kind, _cosine_sim(vec, proto)) for kind, proto in _PROTOTYPES.items()),
        key=lambda item: item[1],
        reverse=True,
    )
    best_kind, best_sim = scored[0]
    second_sim = scored[1][1]

    # Disambiguate Squat vs Shoulder Press & Chest Press vs Bench Press cleanly
    if best_kind in (ExerciseKind.SHOULDER_PRESS, ExerciseKind.SQUAT) and vy >= 0.45 * vtot:
        y_p2p = max(ay[:n]) - min(ay[:n])
        if y_p2p >= 0.85 or gnorm >= 0.12:
            best_kind = ExerciseKind.SHOULDER_PRESS
        else:
            best_kind = ExerciseKind.SQUAT
    elif best_kind in (ExerciseKind.CHEST_PRESS, ExerciseKind.BENCH_PRESS) and vz >= 0.45 * vtot:
        best_kind = ExerciseKind.CHEST_PRESS if abs(my) > abs(mz) else ExerciseKind.BENCH_PRESS

    if best_sim < 0.72:
        return ExerciseKind.UNKNOWN, round(best_sim, 3)
    return best_kind, round(min(0.99, best_sim), 3)


def count_reps_causal(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    sample_rate_hz: float = 100.0,
    min_prominence: float = 0.09,
    min_period_s: float = 0.75,
) -> list[float]:
    """Return rep completion timestamps (seconds from start) using causal envelope peaks."""
    n = min(len(ax), len(ay), len(az))
    if n < max(10, int(sample_rate_hz)):
        return []

    mx, my, mz = statistics.fmean(ax[:n]), statistics.fmean(ay[:n]), statistics.fmean(az[:n])
    var_axes = [
        statistics.fmean((ax[i] - mx) ** 2 for i in range(n)),
        statistics.fmean((ay[i] - my) ** 2 for i in range(n)),
        statistics.fmean((az[i] - mz) ** 2 for i in range(n)),
    ]
    dom_idx = var_axes.index(max(var_axes))
    raw_sig = [ax[:n], ay[:n], az[:n]][dom_idx]

    # If forearm rotational gyro variance dominates (e.g. curls), pick primary gyro axis
    if gx_dps and gy_dps and gz_dps:
        m = min(n, len(gx_dps), len(gy_dps), len(gz_dps))
        gx_rms = math.sqrt(statistics.fmean(v * v for v in gx_dps[:m]))
        if gx_rms > 45.0 and max(var_axes) < 0.08:
            raw_sig = [v / 250.0 for v in gx_dps[:m]]

    win = max(3, int(round(0.25 * sample_rate_hz)))
    smooth = [
        statistics.fmean(raw_sig[max(0, i - win + 1) : i + 1])
        for i in range(len(raw_sig))
    ]
    min_gap_samples = max(2, int(round(min_period_s * sample_rate_hz)))

    reps_s: list[float] = []
    looking_for_peak = True
    cur_min = smooth[0]
    cur_max = smooth[0]
    last_rep_i = -min_gap_samples

    for i in range(1, len(smooth)):
        v = smooth[i]
        if looking_for_peak:
            if v > cur_max:
                cur_max = v
            if v < cur_min:
                cur_min = v
            if cur_max - cur_min >= min_prominence and cur_max - v >= min_prominence * 0.45:
                if i - last_rep_i >= min_gap_samples:
                    reps_s.append(round(i / sample_rate_hz, 3))
                    last_rep_i = i
                    looking_for_peak = False
                    cur_min = v
        else:
            if v < cur_min:
                cur_min = v
            if v > cur_max:
                cur_max = v
            if v - cur_min >= min_prominence * 0.45:
                looking_for_peak = True
                cur_max = v
    if looking_for_peak and (cur_max - cur_min) >= min_prominence and (len(smooth) - 1 - last_rep_i) >= min_gap_samples:
        reps_s.append(round((len(smooth) - 1) / sample_rate_hz, 3))
    return reps_s


def analyze_gym_session(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    sample_rate_hz: float = 100.0,
    start_unix: float = 0.0,
    max_inter_rep_s: float = 6.0,
    min_reps_per_set: int = 3,
    source: str = "r21_primary_100hz",
) -> GymWorkoutSummary:
    """Segment continuous IMU stream into discrete exercise sets & intervening rest intervals."""
    rep_times = count_reps_causal(
        ax, ay, az, gx_dps, gy_dps, gz_dps, sample_rate_hz=sample_rate_hz
    )
    if len(rep_times) < min_reps_per_set:
        return GymWorkoutSummary(sets=[], rests=[], total_reps=0)

    clusters: list[list[float]] = [[rep_times[0]]]
    for t in rep_times[1:]:
        if t - clusters[-1][-1] <= max_inter_rep_s:
            clusters[-1].append(t)
        else:
            clusters.append([t])

    sets: list[ExerciseSetSegment] = []
    for cl in clusters:
        if len(cl) < min_reps_per_set:
            continue
        i0 = max(0, int(round((cl[0] - 1.0) * sample_rate_hz)))
        i1 = min(len(ax), int(round((cl[-1] + 0.5) * sample_rate_hz)))
        ex, conf = classify_exercise_window(
            ax[i0:i1],
            ay[i0:i1],
            az[i0:i1],
            gx_dps[i0:i1] if gx_dps else None,
            gy_dps[i0:i1] if gy_dps else None,
            gz_dps[i0:i1] if gz_dps else None,
        )
        sets.append(
            ExerciseSetSegment(
                start_unix=round(start_unix + max(0.0, cl[0] - 1.0), 2),
                end_unix=round(start_unix + cl[-1], 2),
                exercise=ex,
                rep_count=len(cl),
                confidence=conf,
                source=source,
            )
        )

    rests: list[RestSegment] = []
    for a, b in zip(sets, sets[1:]):
        dur = b.start_unix - a.end_unix
        if dur >= 10.0:
            rests.append(RestSegment(start_unix=a.end_unix, end_unix=b.start_unix, duration_seconds=round(dur, 2)))

    return GymWorkoutSummary(sets=sets, rests=rests, total_reps=sum(s.rep_count for s in sets))
