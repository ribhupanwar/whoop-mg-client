"""Gym exercise classification, repetition counting, and set/rest segmentation.

Clean-room causal kinematic engine over R21 (100 Hz 6-DOF IMU) or R22 Tag-6 (25 Hz accel fallback).
Supports all 12 Phase 38 exercises: Bench Press, Chest Press, Shoulder Press, Bicep Curl,
Tricep Extension, Squat, Deadlift, Lunge, Dumbbell Row, Lateral Raise, Push-Up, Pull-Up,
plus explicit Unknown rejection, partial-rep rejection, and intra-set superset transition splitting.
"""

from __future__ import annotations

from dataclasses import dataclass
from enum import Enum
import math
import statistics
from typing import Sequence


class ExerciseKind(str, Enum):
    BENCH_PRESS = "bench_press"
    CHEST_PRESS = "chest_press"
    SHOULDER_PRESS = "shoulder_press"
    BICEP_CURL = "bicep_curl"
    TRICEP_EXTENSION = "tricep_extension"
    SQUAT = "squat"
    DEADLIFT = "deadlift"
    LUNGE = "lunge"
    DUMBBELL_ROW = "dumbbell_row"
    LATERAL_RAISE = "lateral_raise"
    PUSH_UP = "push_up"
    PULL_UP = "pull_up"
    UNKNOWN = "unknown"


# Normalized gravity-posture + dynamic-axis + gyro-energy prototypes:
# [|mean_gx|, |mean_gy|, |mean_gz|, dyn_x_frac, dyn_y_frac, dyn_z_frac, gyro_norm]
_PROTOTYPES: dict[ExerciseKind, tuple[float, ...]] = {
    ExerciseKind.SHOULDER_PRESS:   (0.16, 0.90, 0.25, 0.02, 0.96, 0.02, 0.16),
    ExerciseKind.CHEST_PRESS:      (0.25, 0.85, 0.35, 0.02, 0.02, 0.96, 0.16),
    ExerciseKind.BENCH_PRESS:      (0.16, 0.22, 0.92, 0.02, 0.02, 0.96, 0.15),
    ExerciseKind.SQUAT:            (0.20, 0.92, 0.20, 0.02, 0.90, 0.08, 0.06),
    ExerciseKind.BICEP_CURL:       (0.18, 0.55, 0.72, 0.02, 0.49, 0.49, 0.92),
    ExerciseKind.TRICEP_EXTENSION: (0.14, 0.80, 0.48, 0.04, 0.76, 0.20, 0.68),
    ExerciseKind.DEADLIFT:         (0.22, 0.88, 0.38, 0.03, 0.68, 0.29, 0.06),
    ExerciseKind.LUNGE:            (0.16, 0.95, 0.18, 0.24, 0.72, 0.04, 0.08),
    ExerciseKind.DUMBBELL_ROW:     (0.36, 0.68, 0.62, 0.58, 0.24, 0.18, 0.24),
    ExerciseKind.LATERAL_RAISE:    (0.76, 0.54, 0.28, 0.72, 0.20, 0.08, 0.48),
    ExerciseKind.PUSH_UP:          (0.58, 0.18, 0.78, 0.06, 0.08, 0.86, 0.04),
    ExerciseKind.PULL_UP:          (0.36, 0.90, 0.22, 0.10, 0.82, 0.08, 0.22),
}


@dataclass(frozen=True)
class ExerciseSetSegment:
    start_unix: float
    end_unix: float
    exercise: ExerciseKind
    rep_count: int
    confidence: float
    source: str
    partial_reps_rejected: int = 0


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
        if m > 0:
            grms = math.sqrt(statistics.fmean(gx_dps[i] ** 2 + gy_dps[i] ** 2 + gz_dps[i] ** 2 for i in range(m)))
            gnorm = min(1.0, grms / 140.0)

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

    # Kinematic confusion-pair disambiguation rules
    if best_kind in (ExerciseKind.SHOULDER_PRESS, ExerciseKind.SQUAT, ExerciseKind.PULL_UP, ExerciseKind.DEADLIFT, ExerciseKind.LUNGE) and vy >= 0.42 * vtot:
        y_p2p = max(ay[:n]) - min(ay[:n])
        if vx / vtot >= 0.16:
            best_kind = ExerciseKind.LUNGE
        elif abs(mx) >= 0.30 and gnorm >= 0.16:
            best_kind = ExerciseKind.PULL_UP
        elif abs(mz) >= 0.32 and vz / vtot >= 0.18 and y_p2p < 0.85:
            best_kind = ExerciseKind.DEADLIFT
        elif y_p2p >= 0.85 or (gnorm >= 0.12 and abs(mx) < 0.25):
            best_kind = ExerciseKind.SHOULDER_PRESS
        else:
            best_kind = ExerciseKind.SQUAT
    elif best_kind in (ExerciseKind.CHEST_PRESS, ExerciseKind.BENCH_PRESS, ExerciseKind.PUSH_UP) and vz >= 0.45 * vtot:
        if abs(mx) >= 0.45 and gnorm <= 0.08:
            best_kind = ExerciseKind.PUSH_UP
        elif abs(my) > abs(mz):
            best_kind = ExerciseKind.CHEST_PRESS
        else:
            best_kind = ExerciseKind.BENCH_PRESS
    elif best_kind in (ExerciseKind.BICEP_CURL, ExerciseKind.TRICEP_EXTENSION):
        if vy / vtot >= 0.62 and abs(my) > abs(mz):
            best_kind = ExerciseKind.TRICEP_EXTENSION
        else:
            best_kind = ExerciseKind.BICEP_CURL
    elif best_kind in (ExerciseKind.DUMBBELL_ROW, ExerciseKind.LATERAL_RAISE):
        if abs(mx) >= 0.55 and gnorm >= 0.35:
            best_kind = ExerciseKind.LATERAL_RAISE
        else:
            best_kind = ExerciseKind.DUMBBELL_ROW

    if best_sim < 0.72:
        return ExerciseKind.UNKNOWN, round(best_sim, 3)
    return best_kind, round(min(0.99, best_sim), 3)


def _count_reps_detailed(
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
) -> tuple[list[float], int]:
    """Return qualified rep timestamps and count of partial reps rejected via adaptive ROM gating."""
    n = min(len(ax), len(ay), len(az))
    if n < max(10, int(sample_rate_hz)):
        return [], 0

    # Project onto local 2s dominant dynamic axis so exercise transitions across axes (e.g. Z->X) keep full rep peaks
    chunk = max(int(round(2.0 * sample_rate_hz)), 10)
    raw_sig_list: list[float] = []
    for base in range(0, n, chunk):
        end = min(n, base + chunk)
        seg_x, seg_y, seg_z = ax[base:end], ay[base:end], az[base:end]
        smx, smy, smz = statistics.fmean(seg_x), statistics.fmean(seg_y), statistics.fmean(seg_z)
        sv = [
            statistics.fmean((v - smx) ** 2 for v in seg_x),
            statistics.fmean((v - smy) ** 2 for v in seg_y),
            statistics.fmean((v - smz) ** 2 for v in seg_z),
        ]
        k = sv.index(max(sv))
        raw_sig_list.extend([v - [smx, smy, smz][k] for v in (seg_x, seg_y, seg_z)[k]])
    raw_sig: Sequence[float] = raw_sig_list

    if gx_dps and gy_dps and gz_dps:
        m = min(n, len(gx_dps), len(gy_dps), len(gz_dps))
        if m > 0:
            grms_all = math.sqrt(statistics.fmean(v * v for v in gx_dps[:m]))
            vtot_all = statistics.fmean(raw_sig_list[i] ** 2 for i in range(n))
            if grms_all > 45.0 and vtot_all < 0.08:
                raw_sig = [v / 250.0 for v in gx_dps[:m]]

    win = max(3, int(round(0.25 * sample_rate_hz)))
    smooth = [
        statistics.fmean(raw_sig[max(0, i - win + 1) : i + 1])
        for i in range(len(raw_sig))
    ]
    min_gap_samples = max(2, int(round(min_period_s * sample_rate_hz)))

    raw_cands: list[tuple[float, float]] = []  # (time_s, rom_excursion)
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
            rom = cur_max - cur_min
            if rom >= min_prominence and cur_max - v >= min_prominence * 0.45:
                if i - last_rep_i >= min_gap_samples:
                    raw_cands.append((round(i / sample_rate_hz, 3), rom))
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
        raw_cands.append((round((len(smooth) - 1) / sample_rate_hz, 3), cur_max - cur_min))

    if len(raw_cands) <= 2:
        return [t for t, _ in raw_cands], 0

    roms_sorted = sorted(r for _, r in raw_cands)
    upper_half = roms_sorted[len(roms_sorted) // 2 :]
    ref_rom = statistics.median(upper_half) if upper_half else roms_sorted[-1]
    rom_floor = max(min_prominence, 0.48 * ref_rom)
    kept = [t for t, r in raw_cands if r >= rom_floor]
    rejected = len(raw_cands) - len(kept)
    return kept, rejected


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
    """Return rep completion timestamps (seconds from start) rejecting partial half-ROM repetitions."""
    reps, _ = _count_reps_detailed(
        ax, ay, az, gx_dps, gy_dps, gz_dps,
        sample_rate_hz=sample_rate_hz,
        min_prominence=min_prominence,
        min_period_s=min_period_s,
    )
    return reps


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
    """Segment continuous IMU stream into discrete exercise sets, intra-set transitions & rest intervals."""
    rep_times, partial_rejected = _count_reps_detailed(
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

    # Split superset transitions inside long clusters when local 3-rep exercise label changes cleanly
    split_clusters: list[list[float]] = []
    for cl in clusters:
        if len(cl) < min_reps_per_set * 2:
            split_clusters.append(cl)
            continue
        sub_labels: list[tuple[ExerciseKind, float]] = []
        for idx_r in range(len(cl)):
            lo_r = max(0, idx_r - 1)
            hi_r = min(len(cl) - 1, idx_r + 1)
            s0 = max(0, int(round((cl[lo_r] - 0.8) * sample_rate_hz)))
            s1 = min(len(ax), int(round((cl[hi_r] + 0.5) * sample_rate_hz)))
            ex_i, c_i = classify_exercise_window(
                ax[s0:s1], ay[s0:s1], az[s0:s1],
                gx_dps[s0:s1] if gx_dps else None,
                gy_dps[s0:s1] if gy_dps else None,
                gz_dps[s0:s1] if gz_dps else None,
            )
            sub_labels.append((ex_i, c_i))
        split_at = None
        for k in range(min_reps_per_set, len(cl) - min_reps_per_set + 1):
            left_ex = [lbl for lbl, _ in sub_labels[:k] if lbl != ExerciseKind.UNKNOWN]
            right_ex = [lbl for lbl, _ in sub_labels[k:] if lbl != ExerciseKind.UNKNOWN]
            if left_ex and right_ex:
                l_dom = max(set(left_ex), key=left_ex.count)
                r_dom = max(set(right_ex), key=right_ex.count)
                if l_dom != r_dom and left_ex.count(l_dom) >= k - 1 and right_ex.count(r_dom) >= (len(cl) - k) - 1:
                    split_at = k
                    break
        if split_at is not None:
            split_clusters.append(cl[:split_at])
            split_clusters.append(cl[split_at:])
        else:
            split_clusters.append(cl)

    sets: list[ExerciseSetSegment] = []
    for cl_idx, cl in enumerate(split_clusters):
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
                partial_reps_rejected=partial_rejected if cl_idx == 0 else 0,
            )
        )

    rests: list[RestSegment] = []
    for i in range(1, len(sets)):
        dur = round(sets[i].start_unix - sets[i - 1].end_unix, 2)
        if dur >= 10.0:
            rests.append(RestSegment(start_unix=sets[i - 1].end_unix, end_unix=sets[i].start_unix, duration_seconds=dur))

    return GymWorkoutSummary(sets=sets, rests=rests, total_reps=sum(s.rep_count for s in sets))
