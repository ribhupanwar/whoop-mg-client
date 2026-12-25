"""Gym exercise classification, repetition counting, and set/rest segmentation.

Clean-room causal kinematic engine over R21 (100 Hz 6-DOF IMU) or R22 Tag-6 (25 Hz accel fallback).
Supports all 12 Phase 38 exercises: Bench Press, Chest Press, Shoulder Press, Bicep Curl,
Tricep Extension, Squat, Deadlift, Lunge, Dumbbell Row, Lateral Raise, Push-Up, Pull-Up,
plus explicit Unknown rejection, partial-rep rejection, and intra-set superset transition splitting.
"""

from __future__ import annotations

from dataclasses import dataclass, replace
from enum import Enum
import base64
import json
import math
from pathlib import Path
import sqlite3
import statistics
from typing import Sequence

from whoop.titan_activity_intelligence import (
    OrientationMode,
    TitanV2Bundle,
    assess_r21_window_quality_v2,
    count_reps_physics_v2,
    extract_titan_gym_features_v2,
    load_default_titan_v2_bundle,
    score_titan_forest_v2,
)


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


class ExerciseFamily(str, Enum):
    PRESS = "press"
    LOWER_HINGE = "lower_hinge"
    ROTATIONAL_ISOLATION = "rotational_isolation"
    UNKNOWN = "unknown"


_FAMILY_MAP: dict[ExerciseKind, ExerciseFamily] = {
    ExerciseKind.BENCH_PRESS: ExerciseFamily.PRESS,
    ExerciseKind.CHEST_PRESS: ExerciseFamily.PRESS,
    ExerciseKind.SHOULDER_PRESS: ExerciseFamily.PRESS,
    ExerciseKind.PUSH_UP: ExerciseFamily.PRESS,
    ExerciseKind.SQUAT: ExerciseFamily.LOWER_HINGE,
    ExerciseKind.DEADLIFT: ExerciseFamily.LOWER_HINGE,
    ExerciseKind.LUNGE: ExerciseFamily.LOWER_HINGE,
    ExerciseKind.PULL_UP: ExerciseFamily.LOWER_HINGE,
    ExerciseKind.BICEP_CURL: ExerciseFamily.ROTATIONAL_ISOLATION,
    ExerciseKind.TRICEP_EXTENSION: ExerciseFamily.ROTATIONAL_ISOLATION,
    ExerciseKind.DUMBBELL_ROW: ExerciseFamily.ROTATIONAL_ISOLATION,
    ExerciseKind.LATERAL_RAISE: ExerciseFamily.ROTATIONAL_ISOLATION,
    ExerciseKind.UNKNOWN: ExerciseFamily.UNKNOWN,
}


def exercise_family(kind: ExerciseKind) -> ExerciseFamily:
    return _FAMILY_MAP.get(kind, ExerciseFamily.UNKNOWN)


# Clean-room STRAP 14-D Multi-Centroid Embedding Classifier (independent of any external model weights):
# 3 L2-normalized sub-centroids per exercise covering varied wrist tilt & tempo around nominal posture:
# [|gx|, |gy|, |gz|, vx/vtot, vy/vtot, vz/vtot, gyro_ratio, grot_x, grot_y, grot_z, vert_score, lat_ratio, crest, coherence]
def _l2_normalize(v: Sequence[float]) -> tuple[float, ...]:
    norm = math.sqrt(sum(x * x for x in v))
    if norm <= 1e-12:
        return tuple(0.0 for _ in v)
    return tuple(x / norm for x in v)


_BASE_14D_CENTERS: dict[ExerciseKind, list[tuple[float, ...]]] = {
    ExerciseKind.SHOULDER_PRESS: [
        (0.16, 0.90, 0.25, 0.02, 0.96, 0.02, 0.25, 0.78, 0.14, 0.08, 0.82, 0.04, 0.56, 0.55),
        (0.20, 0.86, 0.30, 0.06, 0.90, 0.04, 0.32, 0.72, 0.18, 0.10, 0.78, 0.10, 0.58, 0.45),
        (0.12, 0.94, 0.18, 0.04, 0.92, 0.04, 0.22, 0.76, 0.16, 0.08, 0.88, 0.08, 0.55, 0.60),
    ],
    ExerciseKind.CHEST_PRESS: [
        (0.25, 0.85, 0.35, 0.02, 0.02, 0.96, 0.26, 0.78, 0.14, 0.08, 0.75, 0.98, 0.56, 0.45),
        (0.20, 0.82, 0.44, 0.06, 0.08, 0.86, 0.30, 0.74, 0.16, 0.10, 0.69, 0.92, 0.58, 0.40),
        (0.30, 0.88, 0.26, 0.04, 0.06, 0.90, 0.22, 0.76, 0.16, 0.08, 0.81, 0.94, 0.55, 0.50),
    ],
    ExerciseKind.BENCH_PRESS: [
        (0.16, 0.22, 0.92, 0.02, 0.02, 0.96, 0.25, 0.78, 0.14, 0.08, 0.15, 0.98, 0.56, 0.45),
        (0.22, 0.28, 0.88, 0.06, 0.06, 0.88, 0.28, 0.74, 0.16, 0.10, 0.20, 0.94, 0.58, 0.42),
        (0.12, 0.16, 0.96, 0.04, 0.04, 0.92, 0.22, 0.76, 0.16, 0.08, 0.10, 0.96, 0.55, 0.48),
    ],
    ExerciseKind.SQUAT: [
        (0.20, 0.92, 0.20, 0.02, 0.90, 0.08, 0.14, 0.78, 0.14, 0.08, 0.86, 0.10, 0.56, 0.35),
        (0.24, 0.88, 0.26, 0.06, 0.82, 0.12, 0.18, 0.72, 0.18, 0.10, 0.81, 0.18, 0.58, 0.32),
        (0.14, 0.95, 0.15, 0.04, 0.88, 0.08, 0.10, 0.76, 0.16, 0.08, 0.90, 0.12, 0.55, 0.38),
    ],
    ExerciseKind.BICEP_CURL: [
        (0.18, 0.55, 0.72, 0.02, 0.49, 0.49, 0.95, 0.78, 0.14, 0.08, 0.41, 0.51, 0.56, 0.65),
        (0.22, 0.48, 0.78, 0.06, 0.40, 0.54, 0.98, 0.74, 0.16, 0.10, 0.35, 0.60, 0.58, 0.60),
        (0.14, 0.62, 0.66, 0.04, 0.54, 0.42, 0.88, 0.76, 0.16, 0.08, 0.48, 0.46, 0.55, 0.70),
    ],
    ExerciseKind.TRICEP_EXTENSION: [
        (0.14, 0.80, 0.48, 0.04, 0.76, 0.20, 0.86, 0.78, 0.14, 0.08, 0.66, 0.24, 0.56, 0.60),
        (0.18, 0.76, 0.54, 0.08, 0.68, 0.24, 0.92, 0.74, 0.16, 0.10, 0.61, 0.32, 0.58, 0.55),
        (0.12, 0.86, 0.40, 0.04, 0.82, 0.14, 0.80, 0.76, 0.16, 0.08, 0.73, 0.18, 0.55, 0.65),
    ],
    ExerciseKind.DEADLIFT: [
        (0.22, 0.88, 0.38, 0.03, 0.68, 0.29, 0.12, 0.78, 0.14, 0.08, 0.75, 0.32, 0.56, 0.30),
        (0.26, 0.82, 0.44, 0.06, 0.60, 0.34, 0.16, 0.72, 0.18, 0.10, 0.69, 0.40, 0.58, 0.28),
        (0.18, 0.92, 0.32, 0.04, 0.74, 0.22, 0.10, 0.76, 0.16, 0.08, 0.80, 0.26, 0.55, 0.34),
    ],
    ExerciseKind.LUNGE: [
        (0.16, 0.95, 0.18, 0.24, 0.72, 0.04, 0.15, 0.78, 0.14, 0.08, 0.88, 0.28, 0.56, 0.35),
        (0.22, 0.90, 0.22, 0.30, 0.64, 0.06, 0.18, 0.72, 0.18, 0.10, 0.84, 0.36, 0.58, 0.32),
        (0.12, 0.96, 0.14, 0.18, 0.78, 0.04, 0.12, 0.76, 0.16, 0.08, 0.91, 0.22, 0.55, 0.38),
    ],
    ExerciseKind.DUMBBELL_ROW: [
        (0.36, 0.68, 0.62, 0.58, 0.24, 0.18, 0.40, 0.78, 0.14, 0.08, 0.53, 0.76, 0.56, 0.42),
        (0.42, 0.62, 0.66, 0.52, 0.28, 0.20, 0.44, 0.74, 0.16, 0.10, 0.48, 0.72, 0.58, 0.40),
        (0.30, 0.74, 0.56, 0.64, 0.20, 0.16, 0.34, 0.76, 0.16, 0.08, 0.59, 0.80, 0.55, 0.45),
    ],
    ExerciseKind.LATERAL_RAISE: [
        (0.76, 0.54, 0.28, 0.72, 0.20, 0.08, 0.72, 0.78, 0.14, 0.08, 0.63, 0.80, 0.56, 0.55),
        (0.70, 0.58, 0.34, 0.66, 0.24, 0.10, 0.78, 0.74, 0.16, 0.10, 0.62, 0.76, 0.58, 0.52),
        (0.82, 0.48, 0.22, 0.76, 0.16, 0.08, 0.68, 0.76, 0.16, 0.08, 0.63, 0.84, 0.55, 0.58),
    ],
    ExerciseKind.PUSH_UP: [
        (0.58, 0.18, 0.78, 0.06, 0.08, 0.86, 0.08, 0.78, 0.14, 0.08, 0.20, 0.92, 0.56, 0.25),
        (0.52, 0.22, 0.82, 0.08, 0.10, 0.82, 0.12, 0.72, 0.18, 0.10, 0.20, 0.90, 0.58, 0.25),
        (0.64, 0.14, 0.74, 0.08, 0.06, 0.86, 0.06, 0.76, 0.16, 0.08, 0.20, 0.94, 0.55, 0.25),
    ],
    ExerciseKind.PULL_UP: [
        (0.36, 0.90, 0.22, 0.10, 0.82, 0.08, 0.36, 0.78, 0.14, 0.08, 0.84, 0.18, 0.56, 0.42),
        (0.42, 0.86, 0.26, 0.14, 0.76, 0.10, 0.40, 0.74, 0.16, 0.10, 0.80, 0.24, 0.58, 0.40),
        (0.30, 0.93, 0.18, 0.08, 0.86, 0.06, 0.32, 0.76, 0.16, 0.08, 0.88, 0.14, 0.55, 0.45),
    ],
}

MULTI_CENTROIDS_14D: dict[ExerciseKind, tuple[tuple[float, ...], ...]] = {
    k: tuple(_l2_normalize(c) for c in cs) for k, cs in _BASE_14D_CENTERS.items()
}


@dataclass(frozen=True)
class RepEvent:
    onset_s: float
    peak_s: float
    return_s: float
    completion_s: float
    rom: float
    confidence: float = 1.0

    @property
    def concentric_s(self) -> float:
        return round(max(0.0, self.peak_s - self.onset_s), 3)

    @property
    def eccentric_s(self) -> float:
        return round(max(0.0, self.completion_s - self.peak_s), 3)


@dataclass(frozen=True)
class ExerciseSetSegment:
    start_unix: float
    end_unix: float
    exercise: ExerciseKind
    rep_count: int
    confidence: float
    source: str
    partial_reps_rejected: int = 0
    shadow_70d_exercise: ExerciseKind | None = None
    shadow_70d_confidence: float | None = None
    shadow_canonical_exercise: ExerciseKind | None = None
    shadow_canonical_confidence: float | None = None
    shadow_family: ExerciseFamily | None = None
    shadow_hierarchical_exercise: ExerciseKind | None = None
    shadow_hierarchical_confidence: float | None = None
    unilateral_alternating: bool = False
    observed_single_wrist_reps: int = 0
    inferred_alternating_total_reps: int | None = None
    rep_events: tuple[RepEvent, ...] = ()
    titan_v2_exercise: str | None = None
    titan_v2_confidence: float | None = None
    titan_v2_top_candidates: tuple[tuple[str, float], ...] = ()
    stage_e_rep_count: int | None = None
    stage_e_channel: str | None = None
    stage_e_periodic_set: bool | None = None
    set_id: str | None = None
    session_id: str | None = None
    revision: int | None = None
    provenance: str | None = None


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


def embed_motion_window(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
) -> tuple[tuple[float, ...], float, float, float]:
    """Compute STRAP's independent 14-D unit-norm kinematic embedding + (dyn_rms, gnorm, crest)."""
    n = min(len(ax), len(ay), len(az))
    mx, my, mz = statistics.fmean(ax[:n]), statistics.fmean(ay[:n]), statistics.fmean(az[:n])
    dx = [ax[i] - mx for i in range(n)]
    dy = [ay[i] - my for i in range(n)]
    dz = [az[i] - mz for i in range(n)]
    vx = statistics.fmean(v * v for v in dx)
    vy = statistics.fmean(v * v for v in dy)
    vz = statistics.fmean(v * v for v in dz)
    vtot = vx + vy + vz
    dyn_rms = math.sqrt(max(0.0, vtot))
    mags = [math.sqrt(dx[i] * dx[i] + dy[i] * dy[i] + dz[i] * dz[i]) for i in range(n)]
    max_dyn = max(mags) if mags else 0.0
    crest = min(1.0, max_dyn / max(1e-6, 4.0 * dyn_rms)) if dyn_rms > 1e-6 else 0.0

    gnorm = 0.0
    grot = (0.78, 0.14, 0.08)
    coherence = 0.35
    if gx_dps and gy_dps and gz_dps:
        m = min(n, len(gx_dps), len(gy_dps), len(gz_dps))
        if m > 0:
            gx2 = statistics.fmean(gx_dps[i] ** 2 for i in range(m))
            gy2 = statistics.fmean(gy_dps[i] ** 2 for i in range(m))
            gz2 = statistics.fmean(gz_dps[i] ** 2 for i in range(m))
            gtot = gx2 + gy2 + gz2
            grms = math.sqrt(max(0.0, gtot))
            gnorm = min(1.0, grms / 140.0)
            if gtot > 1e-6:
                grot = (gx2 / gtot, gy2 / gtot, gz2 / gtot)
            dom_a = dx[:m] if vx >= vy and vx >= vz else (dy[:m] if vy >= vz else dz[:m])
            da_rms = math.sqrt(max(1e-9, statistics.fmean(v * v for v in dom_a)))
            g0_rms = math.sqrt(max(1e-9, gx2))
            if da_rms > 1e-6 and g0_rms > 1e-6:
                # Phase shift between derivative (cos) & linear wave (sin) or in-phase RMS envelope coupling
                coherence = min(1.0, statistics.fmean(abs(dom_a[i] * gx_dps[i]) for i in range(m)) / (da_rms * g0_rms))

    if gy_dps is None and gnorm == 0.0 and vtot < 0.03:
        gnorm = 0.08

    raw = (
        min(1.0, abs(mx)),
        min(1.0, abs(my)),
        min(1.0, abs(mz)),
        vx / max(1e-9, vtot),
        vy / max(1e-9, vtot),
        vz / max(1e-9, vtot),
        gnorm,
        grot[0],
        grot[1],
        grot[2],
        min(1.0, max(0.0, 0.5 + 0.5 * (abs(my) - abs(mz)))),
        min(1.0, (vx + vz) / max(1e-9, vtot)),
        crest,
        coherence,
    )
    return _l2_normalize(raw), dyn_rms, gnorm, crest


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
    """Classify one active gym set window via STRAP unit-norm multi-centroid cosine similarity + unknown rejection."""
    n = min(len(ax), len(ay), len(az))
    if n < 20:
        return ExerciseKind.UNKNOWN, 0.0

    emb, dyn_rms, gnorm, crest = embed_motion_window(ax, ay, az, gx_dps, gy_dps, gz_dps)
    if dyn_rms < min_dynamic_g:
        return ExerciseKind.UNKNOWN, 0.0

    mx, my, mz = statistics.fmean(ax[:n]), statistics.fmean(ay[:n]), statistics.fmean(az[:n])
    vx = statistics.fmean((ax[i] - mx) ** 2 for i in range(n))
    vy = statistics.fmean((ay[i] - my) ** 2 for i in range(n))
    vz = statistics.fmean((az[i] - mz) ** 2 for i in range(n))
    vtot = vx + vy + vz

    # Score class via max cosine similarity across each exercise's unit-norm sub-centroids
    class_scores: list[tuple[ExerciseKind, float]] = []
    for kind, protos in MULTI_CENTROIDS_14D.items():
        best_c = max(sum(a * b for a, b in zip(emb, p)) for p in protos)
        class_scores.append((kind, best_c))
    class_scores.sort(key=lambda item: item[1], reverse=True)
    best_kind, best_sim = class_scores[0]

    # Reject sparse non-periodic chaotic impulse transients (periodic lifts have crest sqrt(2) ~= 1.41 <= 2.3x RMS -> normalized <= 0.58)
    max_axis_frac = max(vx, vy, vz) / max(1e-9, vtot)
    if crest >= 0.65 and max_axis_frac < 0.75:
        return ExerciseKind.UNKNOWN, round(max(0.0, best_sim * 0.65), 3)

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

    if best_sim < 0.78:
        return ExerciseKind.UNKNOWN, round(best_sim, 3)
    return best_kind, round(min(0.99, best_sim), 3)


def embed_motion_window_64d(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    sample_rate_hz: float = 50.0,
) -> tuple[float, ...]:
    """Build STRAP's 64-D L2 unit-norm temporal+kinematic embedding (selected by RecoFit real validation)."""
    n = min(len(ax), len(ay), len(az))
    if n < 10:
        return (0.0,) * 64
    emb14, _, _, _ = embed_motion_window(ax, ay, az, gx_dps, gy_dps, gz_dps)
    gx_seq = gx_dps[:n] if gx_dps and len(gx_dps) >= n else [0.0] * n
    gy_seq = gy_dps[:n] if gy_dps and len(gy_dps) >= n else [0.0] * n
    gz_seq = gz_dps[:n] if gz_dps and len(gz_dps) >= n else [0.0] * n
    bin_sz = max(1, int(round(sample_rate_hz / 10.0)))
    cols = [
        [statistics.fmean(arr[i : min(n, i + bin_sz)]) for i in range(0, max(1, n - bin_sz + 1), bin_sz)]
        for arr in (ax[:n], ay[:n], az[:n], gx_seq, gy_seq, gz_seq)
    ]
    feats = list(emb14)
    for col in cols:
        m = statistics.fmean(col)
        c = [v - m for v in col]
        e = sum(v * v for v in c)
        feats.append(math.sqrt(e / len(c)))
        for lag in (5, 10):
            feats.append(sum(c[i] * c[i - lag] for i in range(lag, len(c))) / e if e > 1e-12 and len(c) > lag else 0.0)
    # Append 32 -> 64 temporal descriptors (mean, lags 20/30, 10%/90% quantiles, magnitude norms)
    extra: list[float] = []
    for col in cols:
        m = statistics.fmean(col)
        c = [v - m for v in col]
        e = sum(v * v for v in c)
        extra.append(m)
        for lag in (20, 30):
            extra.append(sum(c[i] * c[i - lag] for i in range(lag, len(c))) / e if e > 1e-12 and len(c) > lag else 0.0)
        srt = sorted(col)
        extra.extend([srt[int(0.1 * len(srt))], srt[min(len(srt) - 1, int(0.9 * len(srt)))]])
    amag = [math.sqrt(ax[i] ** 2 + ay[i] ** 2 + az[i] ** 2) for i in range(n)]
    am = statistics.fmean(amag)
    extra.extend([am, math.sqrt(statistics.fmean((v - am) ** 2 for v in amag))])
    return _l2_normalize((feats + extra)[:64])


def embed_motion_window_70d(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    sample_rate_hz: float = 50.0,
) -> tuple[float, ...]:
    """70-D L2 unit-norm embedding: 64-D temporal+kinematic + 6 gravity-aligned physics invariants."""
    n = min(len(ax), len(ay), len(az))
    if n < 10:
        return (0.0,) * 70
    f64 = list(embed_motion_window_64d(ax, ay, az, gx_dps, gy_dps, gz_dps, sample_rate_hz=sample_rate_hz))
    mx, my, mz = statistics.fmean(ax[:n]), statistics.fmean(ay[:n]), statistics.fmean(az[:n])
    gm = max(1e-6, math.sqrt(mx * mx + my * my + mz * mz))
    gh = (mx / gm, my / gm, mz / gm)

    par_vals: list[float] = []
    perp_sq: list[float] = []
    tot_sq: list[float] = []
    for i in range(n):
        dx = ax[i] - mx
        dy = ay[i] - my
        dz = az[i] - mz
        p = dx * gh[0] + dy * gh[1] + dz * gh[2]
        d2 = dx * dx + dy * dy + dz * dz
        par_vals.append(p)
        perp_sq.append(max(0.0, d2 - p * p))
        tot_sq.append(d2)

    mean_tot = max(1e-9, statistics.fmean(tot_sq))
    par_e = statistics.fmean(v * v for v in par_vals) / mean_tot
    perp_e = statistics.fmean(perp_sq) / mean_tot

    alpha = min(0.08, 1.0 / max(8.0, 0.8 * sample_rate_hz))
    bx, by, bz = ax[0], ay[0], az[0]
    dot_gs: list[float] = []
    for i in range(n):
        bx = (1.0 - alpha) * bx + alpha * ax[i]
        by = (1.0 - alpha) * by + alpha * ay[i]
        bz = (1.0 - alpha) * bz + alpha * az[i]
        bm = max(1e-6, math.sqrt(bx * bx + by * by + bz * bz))
        dot_gs.append((bx * gh[0] + by * gh[1] + bz * gh[2]) / bm)
    tilt_sweep = min(2.0, max(dot_gs) - min(dot_gs))
    par_rms = max(1e-6, math.sqrt(statistics.fmean(v * v for v in par_vals)))
    skew_g = max(-3.0, min(3.0, statistics.fmean((v / par_rms) ** 3 for v in par_vals)))

    if gx_dps and gy_dps and gz_dps and len(gx_dps) >= n and len(gy_dps) >= n and len(gz_dps) >= n:
        g_par = [(gx_dps[i] * gh[0] + gy_dps[i] * gh[1] + gz_dps[i] * gh[2]) ** 2 for i in range(n)]
        g_tot = max(1e-6, statistics.fmean(gx_dps[i] ** 2 + gy_dps[i] ** 2 + gz_dps[i] ** 2 for i in range(n)))
        g_par_frac = statistics.fmean(g_par) / g_tot
        rot_par_ratio = min(4.0, math.sqrt(g_tot) / max(0.08, par_rms * 140.0))
    else:
        g_par_frac = 0.0
        rot_par_ratio = 0.0

    return _l2_normalize(f64 + [par_e, perp_e, tilt_sweep, skew_g, g_par_frac, rot_par_ratio])


def classify_shadow_70d(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    sample_rate_hz: float = 50.0,
) -> tuple[ExerciseKind, float]:
    """Shadow 70-D directional+temporal embedding classifier wired alongside heuristic classification."""
    n = min(len(ax), len(ay), len(az))
    if n < 20:
        return ExerciseKind.UNKNOWN, 0.0
    e70 = embed_motion_window_70d(ax, ay, az, gx_dps, gy_dps, gz_dps, sample_rate_hz=sample_rate_hz)
    emb14, _, _, _ = embed_motion_window(ax, ay, az, gx_dps, gy_dps, gz_dps)
    diff_par_perp = e70[64] - e70[65]
    tilt_sweep = e70[66]
    scores: list[tuple[ExerciseKind, float]] = []
    for kind, protos in MULTI_CENTROIDS_14D.items():
        base_s = max(sum(a * b for a, b in zip(emb14, p)) for p in protos)
        adj = 0.0
        if kind in (ExerciseKind.SHOULDER_PRESS, ExerciseKind.SQUAT, ExerciseKind.PULL_UP, ExerciseKind.DEADLIFT):
            adj = 0.25 * diff_par_perp
        elif kind in (ExerciseKind.CHEST_PRESS, ExerciseKind.BENCH_PRESS, ExerciseKind.PUSH_UP):
            adj = -0.25 * diff_par_perp
        elif kind in (ExerciseKind.LATERAL_RAISE, ExerciseKind.BICEP_CURL):
            adj = 0.20 * tilt_sweep
        scores.append((kind, base_s + adj))
    scores.sort(key=lambda item: item[1], reverse=True)
    best_kind, best_sc = scores[0]
    if best_sc < 0.70:
        return ExerciseKind.UNKNOWN, round(max(0.0, best_sc), 3)
    return best_kind, round(min(0.99, max(0.0, best_sc)), 3)


def embed_canonical_temporal_56d(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    sample_rate_hz: float = 50.0,
) -> list[float]:
    """Canonical gravity-aligned (e_g, e_h1, e_h2) + multi-lag ACF + 3-band DFT 56-D motion embedding."""
    n = min(len(ax), len(ay), len(az))
    if n < 10:
        return [0.0] * 56
    mx, my, mz = statistics.fmean(ax[:n]), statistics.fmean(ay[:n]), statistics.fmean(az[:n])
    gm = max(1e-6, math.sqrt(mx * mx + my * my + mz * mz))
    eg = (mx / gm, my / gm, mz / gm)

    dx = [ax[i] - mx for i in range(n)]
    dy = [ay[i] - my for i in range(n)]
    dz = [az[i] - mz for i in range(n)]
    hx: list[float] = []
    hy: list[float] = []
    hz_v: list[float] = []
    h_mags: list[float] = []
    for i in range(n):
        p = dx[i] * eg[0] + dy[i] * eg[1] + dz[i] * eg[2]
        vx, vy, vz = dx[i] - p * eg[0], dy[i] - p * eg[1], dz[i] - p * eg[2]
        hx.append(vx)
        hy.append(vy)
        hz_v.append(vz)
        h_mags.append(vx * vx + vy * vy + vz * vz)

    pk_i = max(range(n), key=lambda k: h_mags[k])
    hm = math.sqrt(h_mags[pk_i])
    if hm > 1e-4:
        eh1 = (hx[pk_i] / hm, hy[pk_i] / hm, hz_v[pk_i] / hm)
    else:
        ref = (1.0, 0.0, 0.0) if abs(eg[0]) < 0.8 else (0.0, 1.0, 0.0)
        d = ref[0] * eg[0] + ref[1] * eg[1] + ref[2] * eg[2]
        ox, oy, oz = ref[0] - d * eg[0], ref[1] - d * eg[1], ref[2] - d * eg[2]
        om = max(1e-6, math.sqrt(ox * ox + oy * oy + oz * oz))
        eh1 = (ox / om, oy / om, oz / om)
    eh2 = (
        eg[1] * eh1[2] - eg[2] * eh1[1],
        eg[2] * eh1[0] - eg[0] * eh1[2],
        eg[0] * eh1[1] - eg[1] * eh1[0],
    )

    a_par = [dx[i] * eg[0] + dy[i] * eg[1] + dz[i] * eg[2] for i in range(n)]
    a_h1 = [dx[i] * eh1[0] + dy[i] * eh1[1] + dz[i] * eh1[2] for i in range(n)]
    a_h2 = [dx[i] * eh2[0] + dy[i] * eh2[1] + dz[i] * eh2[2] for i in range(n)]

    gx_p = list(gx_dps[:n]) if gx_dps and len(gx_dps) >= n else [0.0] * n
    gy_p = list(gy_dps[:n]) if gy_dps and len(gy_dps) >= n else [0.0] * n
    gz_p = list(gz_dps[:n]) if gz_dps and len(gz_dps) >= n else [0.0] * n
    g_par = [gx_p[i] * eg[0] + gy_p[i] * eg[1] + gz_p[i] * eg[2] for i in range(n)]
    g_h1 = [gx_p[i] * eh1[0] + gy_p[i] * eh1[1] + gz_p[i] * eh1[2] for i in range(n)]
    g_h2 = [gx_p[i] * eh2[0] + gy_p[i] * eh2[1] + gz_p[i] * eh2[2] for i in range(n)]

    feats: list[float] = [gm, abs(eg[0]), abs(eg[1]), abs(eg[2])]
    can_axes = (a_par, a_h1, a_h2, g_par, g_h1, g_h2)
    tot_ae = max(1e-9, sum(statistics.fmean(v * v for v in arr) for arr in can_axes[:3]))
    tot_ge = max(1e-6, sum(statistics.fmean(v * v for v in arr) for arr in can_axes[3:]))
    for idx, arr in enumerate(can_axes):
        e = statistics.fmean(v * v for v in arr)
        feats.append(e / (tot_ae if idx < 3 else tot_ge))
        feats.append(math.sqrt(e))
        srt = sorted(arr)
        feats.append(srt[min(n - 1, int(0.9 * n))] - srt[int(0.1 * n)])
        for sec in (0.3, 0.8, 1.5, 2.5):
            lag = int(round(sec * sample_rate_hz))
            if n > lag > 0 and e > 1e-9:
                feats.append(statistics.fmean(arr[i] * arr[i - lag] for i in range(lag, n)) / e)
            else:
                feats.append(0.0)

    amag = [math.sqrt(dx[i] ** 2 + dy[i] ** 2 + dz[i] ** 2) for i in range(n)]
    gmag = [math.sqrt(gx_p[i] ** 2 + gy_p[i] ** 2 + gz_p[i] ** 2) for i in range(n)]
    for sig in (amag, a_par, gmag):
        m = statistics.fmean(sig)
        c = [v - m for v in sig]
        bands: list[float] = []
        for f_lo, f_hi in ((0.15, 0.45), (0.45, 1.20), (1.20, 3.00)):
            p_band = 0.0
            for f in (f_lo, 0.5 * (f_lo + f_hi), f_hi):
                w2 = 2.0 * (2.0 * math.pi * f / sample_rate_hz)
                cs_s, sn_s = math.cos(w2), math.sin(w2)
                c_r, s_r = 1.0, 0.0
                re_v = 0.0
                im_v = 0.0
                for i in range(0, n, 2):
                    ci = c[i]
                    re_v += ci * c_r
                    im_v += ci * s_r
                    c_next = c_r * cs_s - s_r * sn_s
                    s_r = c_r * sn_s + s_r * cs_s
                    c_r = c_next
                p_band += re_v * re_v + im_v * im_v
            bands.append(p_band)
        btot = max(1e-9, sum(bands))
        feats.extend(b / btot for b in bands)
    amag_sd = math.sqrt(statistics.fmean((v - statistics.fmean(amag)) ** 2 for v in amag))
    feats.append(amag_sd / max(1e-6, statistics.fmean(amag)))
    return feats


def _balanced_partitions(vecs: Sequence[Sequence[float]], k: int) -> list[list[Sequence[float]]]:
    """Split ``vecs`` into at most ``k`` contiguous, evenly sized groups.

    Deriving a stride as ``len(vecs) // k`` over-produces groups whenever the sample
    count is not an exact multiple of ``k`` (9 samples with ``k=4`` yields 5 centroids),
    so per-class centroid cardinality silently exceeded the ``k_per_class`` contract.
    Partitioning into exactly ``min(len(vecs), k)`` groups bounds cardinality and is
    identical to the previous stride whenever ``len(vecs)`` is a multiple of ``k``.
    """
    n = len(vecs)
    m = min(n, max(1, k))
    if m <= 0:
        return []
    base, rem = divmod(n, m)
    parts: list[list[Sequence[float]]] = []
    start = 0
    for i in range(m):
        size = base + (1 if i < rem else 0)
        if size <= 0:
            continue
        parts.append(list(vecs[start : start + size]))
        start += size
    return parts


def fit_canonical_multi_centroid(
    samples_by_label: dict[str, Sequence[Sequence[float]]],
    *,
    k_per_class: int = 4,
) -> tuple[list[float], list[float], dict[str, list[list[float]]]]:
    """Train z-score normalization and L2-normalized multi-centroids strictly from training features."""
    all_vecs = [list(v) for vecs in samples_by_label.values() for v in vecs]
    if not all_vecs:
        return [0.0] * 56, [1.0] * 56, {}
    d = len(all_vecs[0])
    mu = [statistics.fmean(v[i] for v in all_vecs) for i in range(d)]
    sd = [max(1e-6, math.sqrt(statistics.fmean((v[i] - mu[i]) ** 2 for v in all_vecs))) for i in range(d)]
    centroids: dict[str, list[list[float]]] = {}
    for cls, vecs in sorted(samples_by_label.items()):
        if not vecs:
            continue
        zn = [_l2_normalize([(v[i] - mu[i]) / sd[i] for i in range(d)]) for v in vecs]
        subs = [
            _l2_normalize([statistics.fmean(grp[r][j] for r in range(len(grp))) for j in range(d)])
            for grp in _balanced_partitions(zn, k_per_class)
            if grp
        ]
        if subs:
            centroids[cls] = subs
    return mu, sd, centroids


def score_canonical_multi_centroid(
    feats: Sequence[float],
    mu: Sequence[float],
    sd: Sequence[float],
    centroids: dict[str, Sequence[Sequence[float]]],
    *,
    reject_sim: float = 0.55,
    reject_margin: float = 0.02,
) -> tuple[str | None, float, float]:
    """Score raw feature vector against calibrated L2 multi-centroids with unknown rejection."""
    d = len(mu)
    if not centroids or len(feats) < d:
        return None, 0.0, 0.0
    e = _l2_normalize([(feats[i] - mu[i]) / max(1e-6, sd[i]) for i in range(d)])
    scored = sorted(
        ((cls, max(sum(a * b for a, b in zip(e, c)) for c in cts)) for cls, cts in centroids.items()),
        key=lambda item: item[1],
        reverse=True,
    )
    best_cls, best_sim = scored[0]
    margin = best_sim - (scored[1][1] if len(scored) > 1 else 0.0)
    accepted = best_sim >= reject_sim and margin >= reject_margin
    return (best_cls if accepted else None), best_sim, margin


_CANONICAL_SPECS_12: tuple[tuple[ExerciseKind, tuple[float, float, float, float, float, float, float]], ...] = (
    (ExerciseKind.SHOULDER_PRESS,   (0.15, 0.90, 0.25, 0.05, 0.55, 0.05, 22.0)),
    (ExerciseKind.CHEST_PRESS,      (0.25, 0.85, 0.35, 0.05, 0.05, 0.55, 22.0)),
    (ExerciseKind.BENCH_PRESS,      (0.15, 0.20, 0.92, 0.05, 0.05, 0.55, 22.0)),
    (ExerciseKind.SQUAT,            (0.20, 0.92, 0.20, 0.04, 0.30, 0.10, 8.0)),
    (ExerciseKind.BICEP_CURL,       (0.18, 0.55, 0.72, 0.05, 0.25, 0.25, 130.0)),
    (ExerciseKind.TRICEP_EXTENSION, (0.14, 0.80, 0.48, 0.08, 0.55, 0.20, 95.0)),
    (ExerciseKind.DEADLIFT,         (0.22, 0.88, 0.38, 0.05, 0.42, 0.26, 8.0)),
    (ExerciseKind.LUNGE,            (0.16, 0.95, 0.18, 0.24, 0.48, 0.06, 10.0)),
    (ExerciseKind.DUMBBELL_ROW,     (0.36, 0.68, 0.62, 0.45, 0.24, 0.18, 34.0)),
    (ExerciseKind.LATERAL_RAISE,    (0.76, 0.54, 0.28, 0.55, 0.22, 0.08, 66.0)),
    (ExerciseKind.PUSH_UP,          (0.58, 0.18, 0.78, 0.08, 0.08, 0.48, 4.0)),
    (ExerciseKind.PULL_UP,          (0.36, 0.90, 0.22, 0.12, 0.48, 0.08, 30.0)),
)
_CANONICAL_56D_BUNDLE: tuple[list[float], list[float], dict[str, list[list[float]]]] | None = None


def _get_canonical_56d_bundle() -> tuple[list[float], list[float], dict[str, list[list[float]]]]:
    """Build deterministic multi-centroid canonical 56-D prototypes from STRAP kinematic specifications."""
    global _CANONICAL_56D_BUNDLE
    if _CANONICAL_56D_BUNDLE is not None:
        return _CANONICAL_56D_BUNDLE
    samples_by_label: dict[str, list[list[float]]] = {}
    hz = 50.0
    n = 400
    for kind, (gx, gy, gz, axa, aya, aza, gdps) in _CANONICAL_SPECS_12:
        vecs: list[list[float]] = []
        for rep_hz, tilt in ((0.32, -0.06), (0.40, 0.0), (0.50, 0.06), (0.60, 0.02)):
            w = 2.0 * math.pi * rep_hz
            ct, st = math.cos(tilt), math.sin(tilt)
            ax_l, ay_l, az_l, gx_l, gy_l, gz_l = [], [], [], [], [], []
            for i in range(n):
                s = math.sin(w * (i / hz))
                c = math.cos(w * (i / hz))
                rx, ry, rz = gx + axa * s, gy + aya * s, gz + aza * s
                ax_l.append(rx * ct - rz * st)
                ay_l.append(ry)
                az_l.append(rx * st + rz * ct)
                gx_l.append(gdps * c)
                gy_l.append(0.3 * gdps * s)
                gz_l.append(0.2 * gdps * c)
            vecs.append(embed_canonical_temporal_56d(ax_l, ay_l, az_l, gx_l, gy_l, gz_l, sample_rate_hz=hz))
        samples_by_label[kind.value] = vecs
    _CANONICAL_56D_BUNDLE = fit_canonical_multi_centroid(samples_by_label, k_per_class=4)
    return _CANONICAL_56D_BUNDLE


def classify_canonical_shadow_56d(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    sample_rate_hz: float = 50.0,
) -> tuple[ExerciseKind, float]:
    """Shadow 56-D canonical gravity-aligned + temporal spectral classifier (independent STRAP model)."""
    n = min(len(ax), len(ay), len(az))
    if n < 20:
        return ExerciseKind.UNKNOWN, 0.0
    feats = embed_canonical_temporal_56d(ax, ay, az, gx_dps, gy_dps, gz_dps, sample_rate_hz=sample_rate_hz)
    mu, sd, centroids = _get_canonical_56d_bundle()
    pred_val, sim, _ = score_canonical_multi_centroid(
        feats, mu, sd, centroids, reject_sim=0.52, reject_margin=0.015
    )
    if pred_val is None:
        return ExerciseKind.UNKNOWN, round(max(0.0, sim), 3)
    return ExerciseKind(pred_val), round(min(0.99, max(0.0, sim)), 3)


def _canonical_invariants_9d(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None,
    gy_dps: Sequence[float] | None,
    gz_dps: Sequence[float] | None,
    sample_rate_hz: float,
) -> list[float]:
    """Extract 9 strictly coordinate-free wrist/mount invariants (angular trajectory, impulse, jerk, ratio)."""
    n = min(len(ax), len(ay), len(az))
    if n < 10:
        return [0.0] * 9
    mx, my, mz = statistics.fmean(ax[:n]), statistics.fmean(ay[:n]), statistics.fmean(az[:n])
    gm = max(1e-6, math.sqrt(mx * mx + my * my + mz * mz))
    eg = (mx / gm, my / gm, mz / gm)
    dx = [ax[i] - mx for i in range(n)]
    dy = [ay[i] - my for i in range(n)]
    dz = [az[i] - mz for i in range(n)]
    hx = [dx[i] - (dx[i] * eg[0] + dy[i] * eg[1] + dz[i] * eg[2]) * eg[0] for i in range(n)]
    hy = [dy[i] - (dx[i] * eg[0] + dy[i] * eg[1] + dz[i] * eg[2]) * eg[1] for i in range(n)]
    hz_v = [dz[i] - (dx[i] * eg[0] + dy[i] * eg[1] + dz[i] * eg[2]) * eg[2] for i in range(n)]
    pk_i = max(range(n), key=lambda k: hx[k] * hx[k] + hy[k] * hy[k] + hz_v[k] * hz_v[k])
    hm = math.sqrt(hx[pk_i] ** 2 + hy[pk_i] ** 2 + hz_v[pk_i] ** 2)
    if hm > 1e-4:
        eh1 = (hx[pk_i] / hm, hy[pk_i] / hm, hz_v[pk_i] / hm)
    else:
        ref = (1.0, 0.0, 0.0) if abs(eg[0]) < 0.8 else (0.0, 1.0, 0.0)
        d = ref[0] * eg[0] + ref[1] * eg[1] + ref[2] * eg[2]
        ox, oy, oz = ref[0] - d * eg[0], ref[1] - d * eg[1], ref[2] - d * eg[2]
        om = max(1e-6, math.sqrt(ox * ox + oy * oy + oz * oz))
        eh1 = (ox / om, oy / om, oz / om)
    eh2 = (
        eg[1] * eh1[2] - eg[2] * eh1[1],
        eg[2] * eh1[0] - eg[0] * eh1[2],
        eg[0] * eh1[1] - eg[1] * eh1[0],
    )
    a_par = [dx[i] * eg[0] + dy[i] * eg[1] + dz[i] * eg[2] for i in range(n)]
    par_rms = max(1e-6, math.sqrt(statistics.fmean(v * v for v in a_par)))
    skew_par = max(-3.0, min(3.0, statistics.fmean((v / par_rms) ** 3 for v in a_par)))

    alpha = min(0.05, 1.0 / max(10.0, 2.5 * sample_rate_hz))
    bx, by, bz = ax[0], ay[0], az[0]
    cos_gs: list[float] = []
    for i in range(n):
        bx = (1.0 - alpha) * bx + alpha * ax[i]
        by = (1.0 - alpha) * by + alpha * ay[i]
        bz = (1.0 - alpha) * bz + alpha * az[i]
        bm = max(1e-6, math.sqrt(bx * bx + by * by + bz * bz))
        cos_gs.append((bx * eg[0] + by * eg[1] + bz * eg[2]) / bm)
    cos_gs.sort()
    tilt_sweep = min(2.0, cos_gs[min(n - 1, int(0.9 * n))] - cos_gs[int(0.1 * n)])

    step_d = max(1, int(round(0.1 * sample_rate_hz)))
    if n > step_d:
        j_par = math.sqrt(statistics.fmean((a_par[i] - a_par[i - step_d]) ** 2 for i in range(step_d, n)))
        j_tot = max(
            1e-6,
            math.sqrt(
                statistics.fmean(
                    (dx[i] - dx[i - step_d]) ** 2 + (dy[i] - dy[i - step_d]) ** 2 + (dz[i] - dz[i - step_d]) ** 2
                    for i in range(step_d, n)
                )
            ),
        )
    else:
        j_par, j_tot = 0.0, 1e-6

    amag = [math.sqrt(dx[i] ** 2 + dy[i] ** 2 + dz[i] ** 2) for i in range(n)]
    e_first = statistics.fmean(amag[i] ** 2 for i in range(n // 2))
    e_second = max(1e-9, statistics.fmean(amag[i] ** 2 for i in range(n // 2, n)))
    half_ratio = min(3.0, e_first / e_second)

    gxp = list(gx_dps[:n]) if gx_dps and len(gx_dps) >= n else [0.0] * n
    gyp = list(gy_dps[:n]) if gy_dps and len(gy_dps) >= n else [0.0] * n
    gzp = list(gz_dps[:n]) if gz_dps and len(gz_dps) >= n else [0.0] * n
    g_par = [gxp[i] * eg[0] + gyp[i] * eg[1] + gzp[i] * eg[2] for i in range(n)]
    g_h1 = [gxp[i] * eh1[0] + gyp[i] * eh1[1] + gzp[i] * eh1[2] for i in range(n)]
    g_h2 = [gxp[i] * eh2[0] + gyp[i] * eh2[1] + gzp[i] * eh2[2] for i in range(n)]
    g_tot = max(1e-6, statistics.fmean(gxp[i] ** 2 + gyp[i] ** 2 + gzp[i] ** 2 for i in range(n)))
    g_arc_frac = statistics.fmean(g_h1[i] ** 2 + g_h2[i] ** 2 for i in range(n)) / g_tot
    g_par_frac = statistics.fmean(v * v for v in g_par) / g_tot
    tot_ae = max(1e-9, statistics.fmean(dx[i] ** 2 + dy[i] ** 2 + dz[i] ** 2 for i in range(n)))
    lin_to_rot = min(4.0, math.sqrt(tot_ae) * 140.0 / max(1.0, math.sqrt(g_tot)))

    a_par_srt = sorted(a_par)
    pos_p = max(0.0, a_par_srt[min(n - 1, int(0.95 * n))])
    neg_p = abs(min(0.0, a_par_srt[int(0.05 * n)]))
    impulse_asym = (pos_p - neg_p) / max(1e-6, pos_p + neg_p)

    lag05 = int(round(0.5 * sample_rate_hz))
    amac = (
        statistics.fmean(amag[i] * amag[i - lag05] for i in range(lag05, n))
        / max(1e-9, statistics.fmean(v * v for v in amag))
        if n > lag05 > 0
        else 0.0
    )
    return [skew_par, tilt_sweep, j_par / j_tot, half_ratio, g_arc_frac, g_par_frac, lin_to_rot, impulse_asym, amac]


def _extract_canonical_65_components(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None,
    gy_dps: Sequence[float] | None,
    gz_dps: Sequence[float] | None,
    sample_rate_hz: float,
) -> tuple[list[float], list[float]]:
    """Single-pass extraction returning (f56, inv9) without duplicating canonical rotations."""
    f56 = embed_canonical_temporal_56d(ax, ay, az, gx_dps, gy_dps, gz_dps, sample_rate_hz=sample_rate_hz)
    n = min(len(ax), len(ay), len(az))
    if n < 10:
        return f56, [0.0] * 9
    inv9 = _canonical_invariants_9d(ax, ay, az, gx_dps, gy_dps, gz_dps, sample_rate_hz)
    return f56, inv9


def embed_canonical_hierarchical_62d(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    sample_rate_hz: float = 50.0,
) -> list[float]:
    """Strictly coordinate-free 62-D wrist/mount-invariant embedding (left/right & top/bottom normalized)."""
    f56, inv9 = _extract_canonical_65_components(ax, ay, az, gx_dps, gy_dps, gz_dps, sample_rate_hz)
    return [f56[0]] + f56[4:] + inv9


def _kinematic_pca_cycle_invariants_16d(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None,
    gy_dps: Sequence[float] | None,
    gz_dps: Sequence[float] | None,
    sample_rate_hz: float,
) -> list[float]:
    """Extract 16 coordinate-free 3D PCA, velocity/jerk asymmetry, dip-drive, and cycle-rate invariants."""
    n = min(len(ax), len(ay), len(az))
    if n < 12:
        return [0.0] * 16
    mx, my, mz = statistics.fmean(ax[:n]), statistics.fmean(ay[:n]), statistics.fmean(az[:n])
    gm = max(1e-6, math.sqrt(mx * mx + my * my + mz * mz))
    eg = (mx / gm, my / gm, mz / gm)
    dx = [ax[i] - mx for i in range(n)]
    dy = [ay[i] - my for i in range(n)]
    dz = [az[i] - mz for i in range(n)]
    cxx = statistics.fmean(v * v for v in dx)
    cyy = statistics.fmean(v * v for v in dy)
    czz = statistics.fmean(v * v for v in dz)
    cxy = statistics.fmean(dx[i] * dy[i] for i in range(n))
    cxz = statistics.fmean(dx[i] * dz[i] for i in range(n))
    cyz = statistics.fmean(dy[i] * dz[i] for i in range(n))
    tr_a = max(1e-9, cxx + cyy + czz)
    ux, uy, uz = 1.0, 0.5, 0.25
    for _ in range(18):
        nx = cxx * ux + cxy * uy + cxz * uz
        ny = cxy * ux + cyy * uy + cyz * uz
        nz = cxz * ux + cyz * uy + czz * uz
        nm = math.sqrt(nx * nx + ny * ny + nz * nz)
        if nm <= 1e-12:
            break
        ux, uy, uz = nx / nm, ny / nm, nz / nm
    lam1_a = max(
        0.0,
        ux * (cxx * ux + cxy * uy + cxz * uz)
        + uy * (cxy * ux + cyy * uy + cyz * uz)
        + uz * (cxz * ux + cyz * uy + czz * uz),
    )
    u1_grav_align = abs(ux * eg[0] + uy * eg[1] + uz * eg[2])
    u1_sig = [dx[i] * ux + dy[i] * uy + dz[i] * uz for i in range(n)]
    if u1_grav_align > 0.25 and (ux * eg[0] + uy * eg[1] + uz * eg[2]) < 0.0:
        u1_sig = [-v for v in u1_sig]

    rho = math.exp(-1.0 / (0.65 * sample_rate_hz))
    vel: list[float] = []
    v_par: list[float] = []
    va = vp = 0.0
    scv = (1.0 / sample_rate_hz) * 6.0
    a_par = [dx[i] * eg[0] + dy[i] * eg[1] + dz[i] * eg[2] for i in range(n)]
    for i in range(n):
        va = rho * va + u1_sig[i] * scv
        vel.append(va)
        vp = rho * vp + a_par[i] * scv
        v_par.append(vp)
    vs = sorted(vel)
    vel_asym = (vs[min(n - 1, int(0.9 * n))] - vs[n // 2]) / max(1e-6, vs[min(n - 1, int(0.9 * n))] - vs[int(0.1 * n)])
    par_vel_rms = math.sqrt(statistics.fmean(v * v for v in v_par))
    tot_vel_rms = max(1e-6, math.sqrt(statistics.fmean(v * v for v in vel)))

    dt_j = max(1, int(round(0.08 * sample_rate_hz)))
    amag = [math.sqrt(dx[i] ** 2 + dy[i] ** 2 + dz[i] ** 2) for i in range(n)]
    if n > dt_j:
        jerks = sorted(abs(amag[i] - amag[i - dt_j]) for i in range(dt_j, n))
        jerk_p95 = jerks[min(len(jerks) - 1, int(0.95 * len(jerks)))] / max(1e-6, statistics.fmean(amag))
        jerk_par = math.sqrt(statistics.fmean((a_par[i] - a_par[i - dt_j]) ** 2 for i in range(dt_j, n))) / max(
            1e-6, math.sqrt(tr_a)
        )
    else:
        jerk_p95, jerk_par = 0.0, 0.0
    par_rms = max(1e-6, math.sqrt(statistics.fmean(v * v for v in a_par)))
    neg_p = abs(min(a_par)) / par_rms
    pos_p = max(a_par) / par_rms
    dip_drive = min(3.0, (neg_p * pos_p) / max(1e-6, neg_p + pos_p))
    raw_mag = sorted(math.sqrt(ax[i] ** 2 + ay[i] ** 2 + az[i] ** 2) for i in range(n))
    amag_iqr = (raw_mag[min(n - 1, int(0.90 * n))] - raw_mag[int(0.10 * n)]) / max(1e-6, statistics.fmean(raw_mag))

    g_planarity = g1_grav = g1_u1 = g_par_iqr = g_p95_med = 0.0
    if gx_dps and gy_dps and gz_dps and min(len(gx_dps), len(gy_dps), len(gz_dps)) >= n:
        gxx = statistics.fmean(gx_dps[i] ** 2 for i in range(n))
        gyy = statistics.fmean(gy_dps[i] ** 2 for i in range(n))
        gzz = statistics.fmean(gz_dps[i] ** 2 for i in range(n))
        tr_g = gxx + gyy + gzz
        if tr_g > 1e-4:
            gxy = statistics.fmean(gx_dps[i] * gy_dps[i] for i in range(n))
            gxz = statistics.fmean(gx_dps[i] * gz_dps[i] for i in range(n))
            gyz = statistics.fmean(gy_dps[i] * gz_dps[i] for i in range(n))
            vx_g, vy_g, vz_g = 1.0, 0.5, 0.25
            for _ in range(18):
                nx = gxx * vx_g + gxy * vy_g + gxz * vz_g
                ny = gxy * vx_g + gyy * vy_g + gyz * vz_g
                nz = gxz * vx_g + gyz * vy_g + gzz * vz_g
                nm = math.sqrt(nx * nx + ny * ny + nz * nz)
                if nm <= 1e-12:
                    break
                vx_g, vy_g, vz_g = nx / nm, ny / nm, nz / nm
            lam1_g = max(
                0.0,
                vx_g * (gxx * vx_g + gxy * vy_g + gxz * vz_g)
                + vy_g * (gxy * vx_g + gyy * vy_g + gyz * vz_g)
                + vz_g * (gxz * vx_g + gyz * vy_g + gzz * vz_g),
            )
            g_planarity = lam1_g / tr_g
            g1_grav = abs(vx_g * eg[0] + vy_g * eg[1] + vz_g * eg[2])
            g1_u1 = abs(vx_g * ux + vy_g * uy + vz_g * uz)
            gp_s = sorted(gx_dps[i] * eg[0] + gy_dps[i] * eg[1] + gz_dps[i] * eg[2] for i in range(n))
            g_par_iqr = (gp_s[min(n - 1, int(0.9 * n))] - gp_s[int(0.1 * n)]) / max(1.0, math.sqrt(tr_g))
            gmag_s = sorted(math.sqrt(gx_dps[i] ** 2 + gy_dps[i] ** 2 + gz_dps[i] ** 2) for i in range(n))
            g_p95_med = min(6.0, gmag_s[min(n - 1, int(0.95 * n))] / max(1.0, gmag_s[n // 2]))

    w_box = max(5, int(round(1.0 * sample_rate_hz)))
    ps_x, ps_y, ps_z = [0.0] * (n + 1), [0.0] * (n + 1), [0.0] * (n + 1)
    for i in range(n):
        ps_x[i + 1] = ps_x[i] + ax[i]
        ps_y[i + 1] = ps_y[i] + ay[i]
        ps_z[i + 1] = ps_z[i] + az[i]
    bx = [(ps_x[i + 1] - ps_x[max(0, i + 1 - w_box)]) / min(w_box, i + 1) for i in range(n)]
    by = [(ps_y[i + 1] - ps_y[max(0, i + 1 - w_box)]) / min(w_box, i + 1) for i in range(n)]
    bz = [(ps_z[i + 1] - ps_z[max(0, i + 1 - w_box)]) / min(w_box, i + 1) for i in range(n)]
    tilt_std = min(1.0, math.sqrt(statistics.pvariance(bx) + statistics.pvariance(by) + statistics.pvariance(bz)))

    step10 = max(1, int(round(sample_rate_hz / 10.0)))
    s10 = vel[::step10]
    cycle_hz = 0.0
    if len(s10) >= 40:
        m10 = statistics.fmean(s10)
        c10 = [v - m10 for v in s10]
        e10 = sum(v * v for v in c10)
        if e10 > 1e-9:
            max_l = min(55, len(c10) // 2 - 1)
            ac = [sum(c10[i] * c10[i - l] for i in range(l, len(c10))) / e10 for l in range(max_l + 1)]
            pks = [l for l in range(10, len(ac) - 1) if ac[l] >= ac[l - 1] and ac[l] >= ac[l + 1] and ac[l] >= 0.20]
            if pks:
                cycle_hz = 10.0 / max(pks, key=lambda l: ac[l])
    return [
        lam1_a / tr_a, u1_grav_align, vel_asym, min(2.0, par_vel_rms / tot_vel_rms),
        jerk_p95, jerk_par, dip_drive, amag_iqr,
        g_planarity, g1_grav, g1_u1, g_par_iqr,
        g_p95_med, tilt_std, cycle_hz, min(3.0, par_vel_rms),
    ]


def embed_canonical_hierarchical_78d(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    sample_rate_hz: float = 50.0,
) -> list[float]:
    """Coordinate-free 78-D embedding (62-D canonical + 16-D PCA/jerk/cycle invariants for cross-wrist transfer)."""
    return embed_canonical_hierarchical_62d(
        ax, ay, az, gx_dps, gy_dps, gz_dps, sample_rate_hz=sample_rate_hz
    ) + _kinematic_pca_cycle_invariants_16d(ax, ay, az, gx_dps, gy_dps, gz_dps, sample_rate_hz)


def embed_hybrid_81d(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    sample_rate_hz: float = 50.0,
) -> list[float]:
    """Hybrid 81-D embedding combining 65-D canonical features + 16-D PCA/velocity/jerk/cycle invariants."""
    return embed_hybrid_65d(
        ax, ay, az, gx_dps, gy_dps, gz_dps, sample_rate_hz=sample_rate_hz
    ) + _kinematic_pca_cycle_invariants_16d(ax, ay, az, gx_dps, gy_dps, gz_dps, sample_rate_hz)


def embed_hybrid_65d(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    sample_rate_hz: float = 50.0,
) -> list[float]:
    """Hybrid 65-D embedding combining canonical 56-D gravity frame + 9 angular/impulse invariants."""
    f56, inv9 = _extract_canonical_65_components(ax, ay, az, gx_dps, gy_dps, gz_dps, sample_rate_hz)
    return f56 + inv9


def fit_fisher_centered_multi_centroid(
    samples_by_label: dict[str, Sequence[Sequence[float]]],
    *,
    k_per_class: int = 4,
    floor_w: float = 0.45,
    cap_w: float = 2.2,
    prior_wvar: float | None = None,
) -> tuple[list[float], list[float], list[float], list[float], dict[str, list[list[float]]]]:
    """Train Bayesian-shrunk Fisher-weighted, global-mean-centered L2 multi-centroids strictly from train data."""
    # Use the same canonical class order as Swift for floating-point reductions.
    ordered_samples = [(c, samples_by_label[c]) for c in sorted(samples_by_label) if samples_by_label[c]]
    all_vecs = [list(v) for _, vecs in ordered_samples for v in vecs]
    if not all_vecs:
        return [0.0] * 65, [1.0] * 65, [1.0] * 65, [0.0] * 65, {}
    d = len(all_vecs[0])
    mu = [statistics.fmean(v[i] for v in all_vecs) for i in range(d)]
    sd = [max(1e-6, math.sqrt(statistics.fmean((v[i] - mu[i]) ** 2 for v in all_vecs))) for i in range(d)]
    z_by: dict[str, list[list[float]]] = {
        c: [[(v[i] - mu[i]) / sd[i] for i in range(d)] for v in vs]
        for c, vs in ordered_samples
    }
    c_means = {c: [statistics.fmean(v[i] for v in zs) for i in range(d)] for c, zs in z_by.items()}
    g_mean = [statistics.fmean(v[i] for zs in z_by.values() for v in zs) for i in range(d)]
    n_tot = max(1, len(all_vecs))
    eff_prior = prior_wvar if prior_wvar is not None else max(0.20, min(1.0, 24.0 / n_tot))
    fw: list[float] = []
    for i in range(d):
        if sd[i] <= 1e-5:
            fw.append(0.0)
            continue
        b_var = sum(len(z_by[c]) * (c_means[c][i] - g_mean[i]) ** 2 for c in z_by) / n_tot
        w_var = sum(sum((v[i] - c_means[c][i]) ** 2 for v in z_by[c]) for c in z_by) / n_tot
        fw.append(min(cap_w, max(floor_w, math.sqrt(b_var / (w_var + eff_prior)))))

    w_all = {c: [[z[i] * fw[i] for i in range(d)] for z in zs] for c, zs in z_by.items()}
    w_g = [statistics.fmean(v[i] for zs in w_all.values() for v in zs) for i in range(d)]
    centroids: dict[str, list[list[float]]] = {}
    for cls, vs in sorted(w_all.items()):
        embs = [_l2_normalize([v[i] - w_g[i] for i in range(d)]) for v in vs]
        subs = [
            _l2_normalize([statistics.fmean(grp[r][j] for r in range(len(grp))) for j in range(d)])
            for grp in _balanced_partitions(embs, k_per_class)
            if grp
        ]
        if subs:
            centroids[cls] = subs
    return mu, sd, fw, w_g, centroids


def score_fisher_centered_multi_centroid(
    feats: Sequence[float],
    mu: Sequence[float],
    sd: Sequence[float],
    fw: Sequence[float],
    w_g: Sequence[float],
    centroids: dict[str, Sequence[Sequence[float]]],
    *,
    reject_sim: float = 0.25,
    reject_margin: float = 0.02,
    max_z_radius: float | None = None,
) -> tuple[str | None, float, float]:
    """Score feature vector under regularized Fisher weighting, hubness centering, and optional z-radius OOD gate."""
    d = len(mu)
    if not centroids or len(feats) < d:
        return None, 0.0, 0.0
    e = _l2_normalize([((feats[i] - mu[i]) / max(1e-6, sd[i])) * fw[i] - w_g[i] for i in range(d)])
    scored = sorted(
        ((cls, max(sum(a * b for a, b in zip(e, c)) for c in cts)) for cls, cts in centroids.items()),
        key=lambda item: item[1],
        reverse=True,
    )
    best_cls, best_sim = scored[0]
    margin = best_sim - (scored[1][1] if len(scored) > 1 else 0.0)
    z_ok = True
    if max_z_radius is not None:
        active_sq = [((feats[i] - mu[i]) / max(1e-6, sd[i])) ** 2 for i in range(d) if fw[i] > 0.0]
        if active_sq and math.sqrt(statistics.fmean(active_sq)) > max_z_radius:
            z_ok = False
    accepted = best_sim >= reject_sim and margin >= reject_margin and z_ok
    return (best_cls if accepted else None), best_sim, margin


def score_hierarchical_model(
    feats: Sequence[float],
    mu: Sequence[float],
    sd: Sequence[float],
    centroids: dict[str, Sequence[Sequence[float]]],
    family_by_label: dict[str, str],
    *,
    reject_sim: float = 0.45,
    reject_margin: float = 0.02,
) -> tuple[str | None, str | None, float, float]:
    """Bottom-up hierarchical scoring: returns (family, exact_label_or_None, family_sim, exact_sim)."""
    d = len(mu)
    if not centroids or len(feats) < d:
        return None, None, 0.0, 0.0
    e = _l2_normalize([(feats[i] - mu[i]) / max(1e-6, sd[i]) for i in range(d)])
    ex_scores = sorted(
        ((cls, max(sum(a * b for a, b in zip(e, c)) for c in cts)) for cls, cts in centroids.items()),
        key=lambda item: item[1],
        reverse=True,
    )
    fam_scores: dict[str, float] = {}
    for cls, sc in ex_scores:
        fam = family_by_label.get(cls, "unknown")
        if fam not in fam_scores or sc > fam_scores[fam]:
            fam_scores[fam] = sc
    ranked_fams = sorted(fam_scores.items(), key=lambda kv: kv[1], reverse=True)
    top_fam, fam_sim = ranked_fams[0]
    in_fam = [(cls, sc) for cls, sc in ex_scores if family_by_label.get(cls) == top_fam]
    best_cls, best_sim = in_fam[0]
    margin = best_sim - (in_fam[1][1] if len(in_fam) > 1 else 0.0)
    fam_accepted = fam_sim >= reject_sim
    exact_accepted = fam_accepted and margin >= reject_margin
    return (top_fam if fam_accepted else None), (best_cls if exact_accepted else None), fam_sim, best_sim


_HYBRID_65D_BUNDLE: tuple[list[float], list[float], list[float], list[float], dict[str, list[list[float]]]] | None = None


def _get_hybrid_65d_bundle() -> tuple[list[float], list[float], list[float], list[float], dict[str, list[list[float]]]]:
    global _HYBRID_65D_BUNDLE
    if _HYBRID_65D_BUNDLE is not None:
        return _HYBRID_65D_BUNDLE
    samples_by_label: dict[str, list[list[float]]] = {}
    hz = 50.0
    n = 400
    for kind, (gx, gy, gz, axa, aya, aza, gdps) in _CANONICAL_SPECS_12:
        vecs: list[list[float]] = []
        for rep_hz, tilt in ((0.32, -0.06), (0.40, 0.0), (0.50, 0.06), (0.60, 0.02)):
            w = 2.0 * math.pi * rep_hz
            ct, st = math.cos(tilt), math.sin(tilt)
            ax_l, ay_l, az_l, gx_l, gy_l, gz_l = [], [], [], [], [], []
            for i in range(n):
                s = math.sin(w * (i / hz))
                c = math.cos(w * (i / hz))
                rx, ry, rz = gx + axa * s, gy + aya * s, gz + aza * s
                ax_l.append(rx * ct - rz * st)
                ay_l.append(ry)
                az_l.append(rx * st + rz * ct)
                gx_l.append(gdps * c)
                gy_l.append(0.3 * gdps * s)
                gz_l.append(0.2 * gdps * c)
            vecs.append(embed_hybrid_65d(ax_l, ay_l, az_l, gx_l, gy_l, gz_l, sample_rate_hz=hz))
        samples_by_label[kind.value] = vecs
    _HYBRID_65D_BUNDLE = fit_fisher_centered_multi_centroid(samples_by_label, k_per_class=4)
    return _HYBRID_65D_BUNDLE


def classify_hierarchical_shadow_65d(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    sample_rate_hz: float = 50.0,
) -> tuple[ExerciseFamily, ExerciseKind, float]:
    """Shadow hierarchical Family -> Exact Exercise classifier over Fisher-centered 65-D features."""
    n = min(len(ax), len(ay), len(az))
    if n < 20:
        return ExerciseFamily.UNKNOWN, ExerciseKind.UNKNOWN, 0.0
    feats = embed_hybrid_65d(ax, ay, az, gx_dps, gy_dps, gz_dps, sample_rate_hz=sample_rate_hz)
    mu, sd, fw, w_g, centroids = _get_hybrid_65d_bundle()
    d = len(mu)
    e = _l2_normalize([((feats[i] - mu[i]) / max(1e-6, sd[i])) * fw[i] - w_g[i] for i in range(d)])
    ex_scores = sorted(
        ((cls, max(sum(a * b for a, b in zip(e, c)) for c in cts)) for cls, cts in centroids.items()),
        key=lambda item: item[1],
        reverse=True,
    )
    fam_map = {k.value: exercise_family(k).value for k in ExerciseKind if k != ExerciseKind.UNKNOWN}
    fam_scores: dict[str, float] = {}
    for cls, sc in ex_scores:
        fm = fam_map.get(cls, "unknown")
        if fm not in fam_scores or sc > fam_scores[fm]:
            fam_scores[fm] = sc
    top_fam_s, fam_sim = sorted(fam_scores.items(), key=lambda kv: kv[1], reverse=True)[0]
    in_fam = [(cls, sc) for cls, sc in ex_scores if fam_map.get(cls) == top_fam_s]
    best_cls, best_sim = in_fam[0]
    margin = best_sim - (in_fam[1][1] if len(in_fam) > 1 else 0.0)
    fam = ExerciseFamily(top_fam_s) if fam_sim >= 0.30 else ExerciseFamily.UNKNOWN
    ex = ExerciseKind(best_cls) if (fam != ExerciseFamily.UNKNOWN and margin >= 0.015) else ExerciseKind.UNKNOWN
    conf = best_sim if ex != ExerciseKind.UNKNOWN else fam_sim
    return fam, ex, round(min(0.99, max(0.0, conf)), 3)


def build_temporal_rep_window_11ch(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    sample_rate_hz: float = 50.0,
) -> list[tuple[float, ...]]:
    """Build causal 11-channel motion tensor [usrAcc(3g), rotRate(3 rad/s), gravity(3g), |usrAcc|, |rotRate|]."""
    n = min(len(ax), len(ay), len(az))
    if n == 0:
        return []
    alpha = min(0.05, 1.0 / max(10.0, 2.5 * sample_rate_hz))
    w0 = min(n, max(5, int(sample_rate_hz)))
    bx, by, bz = statistics.fmean(ax[:w0]), statistics.fmean(ay[:w0]), statistics.fmean(az[:w0])
    d2r = math.pi / 180.0
    out: list[tuple[float, ...]] = []
    for i in range(n):
        bx = (1.0 - alpha) * bx + alpha * ax[i]
        by = (1.0 - alpha) * by + alpha * ay[i]
        bz = (1.0 - alpha) * bz + alpha * az[i]
        ux, uy, uz = ax[i] - bx, ay[i] - by, az[i] - bz
        rx = (gx_dps[i] * d2r) if gx_dps and i < len(gx_dps) else 0.0
        ry = (gy_dps[i] * d2r) if gy_dps and i < len(gy_dps) else 0.0
        rz = (gz_dps[i] * d2r) if gz_dps and i < len(gz_dps) else 0.0
        umag = math.sqrt(ux * ux + uy * uy + uz * uz)
        rmag = math.sqrt(rx * rx + ry * ry + rz * rz)
        out.append((ux, uy, uz, rx, ry, rz, bx, by, bz, umag, rmag))
    return out


_ROTATIONAL_EXERCISES = {
    ExerciseKind.LATERAL_RAISE,
    ExerciseKind.BICEP_CURL,
    ExerciseKind.TRICEP_EXTENSION,
    ExerciseKind.DUMBBELL_ROW,
}


def _detect_rep_events_internal(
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
    exercise_hint: ExerciseKind | None = None,
) -> tuple[list[float], int, list[RepEvent]]:
    """Return qualified rep timestamps, rejected partial-rep count, and 4-phase RepEvent sequence."""
    n = min(len(ax), len(ay), len(az))
    if n < max(10, int(sample_rate_hz)):
        return [], 0, []

    # Causal 2.5s EMA gravity separation preserves slow 2-5s human reps across long sets
    alpha = min(0.05, 1.0 / max(10.0, 2.5 * sample_rate_hz))
    w0 = min(n, max(5, int(sample_rate_hz)))
    bx, by, bz = statistics.fmean(ax[:w0]), statistics.fmean(ay[:w0]), statistics.fmean(az[:w0])
    dx: list[float] = []
    dy: list[float] = []
    dz: list[float] = []
    for i in range(n):
        bx = (1.0 - alpha) * bx + alpha * ax[i]
        by = (1.0 - alpha) * by + alpha * ay[i]
        bz = (1.0 - alpha) * bz + alpha * az[i]
        dx.append(ax[i] - bx)
        dy.append(ay[i] - by)
        dz.append(az[i] - bz)

    stds = [math.sqrt(statistics.fmean(v * v for v in arr)) for arr in (dx, dy, dz)]
    if exercise_hint in _ROTATIONAL_EXERCISES:
        use_rotational = True
    elif exercise_hint is not None and exercise_hint != ExerciseKind.UNKNOWN:
        use_rotational = False
    else:
        use_rotational = False
        if gx_dps and gy_dps and gz_dps:
            m = min(n, len(gx_dps), len(gy_dps), len(gz_dps))
            if m > 0:
                gstds = [math.sqrt(statistics.fmean(v * v for v in arr[:m])) for arr in (gx_dps, gy_dps, gz_dps)]
                if max(gstds) > 45.0 and (max(gstds) / 140.0) > max(stds) * 1.15:
                    use_rotational = True

    chunk = max(int(round(2.0 * sample_rate_hz)), 10)
    # Consistent single dominant axis per already-segmented set avoids mid-rep 2s axis-flip transients;
    # switch to median-chunk energy only for linear lifts when an >8x unrack outlier spike inflates a secondary axis.
    if exercise_hint is not None:
        dom_k = stds.index(max(stds))
        if not use_rotational:
            c_vars: list[list[float]] = [[], [], []]
            for base in range(0, n, chunk):
                end = min(n, base + chunk)
                if end - base >= max(5, chunk // 2):
                    for k, arr in enumerate((dx, dy, dz)):
                        c_vars[k].append(statistics.fmean(v * v for v in arr[base:end]))
            if len(c_vars[dom_k]) >= 3:
                med_d = max(0.02, statistics.median(c_vars[dom_k]))
                if max(c_vars[dom_k]) > 8.0 * med_d:
                    med_e = [statistics.median(cs) for cs in c_vars]
                    dom_k = med_e.index(max(med_e))
        raw_lin = (dx, dy, dz)[dom_k]
    else:
        raw_lin = []
        for base in range(0, n, chunk):
            end = min(n, base + chunk)
            sv = [
                statistics.fmean(v * v for v in dx[base:end]),
                statistics.fmean(v * v for v in dy[base:end]),
                statistics.fmean(v * v for v in dz[base:end]),
            ]
            k = sv.index(max(sv))
            raw_lin.extend((dx, dy, dz)[k][base:end])

    if exercise_hint == ExerciseKind.SHOULDER_PRESS:
        mx, my, mz = statistics.fmean(ax[:n]), statistics.fmean(ay[:n]), statistics.fmean(az[:n])
        gm = max(1e-6, math.sqrt(mx * mx + my * my + mz * mz))
        gh = (mx / gm, my / gm, mz / gm)
        g_proj = [dx[i] * gh[0] + dy[i] * gh[1] + dz[i] * gh[2] for i in range(n)]
        if math.sqrt(statistics.fmean(v * v for v in g_proj)) >= 0.70 * max(stds):
            raw_lin = g_proj

    if use_rotational:
        raw_sig: Sequence[float] = raw_lin
    else:
        # Leaky velocity integration suppresses concentric/eccentric double-bounce peaks in linear presses
        rho = math.exp(-1.0 / (0.65 * sample_rate_hz))
        vel: list[float] = []
        v_acc = 0.0
        scale_v = (1.0 / sample_rate_hz) * 6.0
        for a in raw_lin:
            v_acc = rho * v_acc + a * scale_v
            vel.append(v_acc)
        raw_sig = vel

    win = max(3, int(round(0.28 * sample_rate_hz)))
    ps_sm = [0.0] * (n + 1)
    for i, v in enumerate(raw_sig):
        ps_sm[i + 1] = ps_sm[i] + v
    smooth = [(ps_sm[i + 1] - ps_sm[max(0, i - win + 1)]) / min(win, i + 1) for i in range(n)]

    # Estimate fundamental rep period up to 5.5s using local-max 10 Hz ACF (rejects zero-lag smoothing flank)
    step10 = max(1, int(round(sample_rate_hz / 10.0)))
    s10 = [smooth[i] for i in range(0, n, step10)]
    min_gap_s = 0.85 if use_rotational else max(min_period_s, 1.00 if exercise_hint is not None else min_period_s)
    if len(s10) >= 50 and not use_rotational:
        m10 = statistics.fmean(s10)
        c10 = [v - m10 for v in s10]
        e10 = sum(v * v for v in c10)
        if e10 > 1e-9:
            max_lag = min(56, len(c10) // 2)
            acf = {
                lag: sum(c10[i] * c10[i - lag] for i in range(lag, len(c10))) / e10
                for lag in range(8, max_lag + 1)
            }
            loc_pks = [l for l in range(10, max_lag) if acf[l] >= acf[l - 1] and acf[l] >= acf[l + 1]]
            cand_lags = loc_pks if loc_pks else list(range(10, max_lag))
            if cand_lags:
                best_lag = max(cand_lags, key=lambda k: acf[k])
                if best_lag < 16:
                    dbl = best_lag * 2
                    for cand_d in (dbl - 1, dbl, dbl + 1):
                        if cand_d in acf and acf[cand_d] > 1.05 * max(0.0, acf[best_lag]) and acf[cand_d] >= 0.25:
                            best_lag = cand_d
                            break
                if acf[best_lag] >= 0.25:
                    est_period_s = best_lag / 10.0
                    min_gap_s = max(min_gap_s, 0.85 * est_period_s)
                    # Adapt velocity leak tau=0.85s when dominant cycle is slow (>2.8s)
                    if est_period_s > 2.8:
                        rho_slow = math.exp(-1.0 / (0.85 * sample_rate_hz))
                        vel_slow: list[float] = []
                        v_acc = 0.0
                        for a in raw_lin:
                            v_acc = rho_slow * v_acc + a * scale_v
                            vel_slow.append(v_acc)
                        ps_sl = [0.0] * (n + 1)
                        for i, v in enumerate(vel_slow):
                            ps_sl[i + 1] = ps_sl[i] + v
                        smooth = [(ps_sl[i + 1] - ps_sl[max(0, i - win + 1)]) / min(win, i + 1) for i in range(n)]

    srt = sorted(smooth)
    dyn_range = max(
        srt[min(n - 1, int(0.90 * n))] - srt[int(0.10 * n)],
        0.65 * (srt[min(n - 1, int(0.98 * n))] - srt[int(0.02 * n)]),
    )
    if dyn_range < 0.05:
        return [], 0, []
    eff_prom = max(min_prominence, 0.28 * dyn_range)
    min_gap_samples = max(2, int(round(min_gap_s * sample_rate_hz)))

    raw_cands: list[RepEvent] = []
    looking_for_peak = True
    cur_min = smooth[0]
    cur_max = smooth[0]
    min_idx = 0
    max_idx = 0
    last_rep_i = -min_gap_samples

    for i in range(1, len(smooth)):
        v = smooth[i]
        if looking_for_peak:
            if v > cur_max:
                cur_max = v
                max_idx = i
            if v < cur_min:
                cur_min = v
                min_idx = i
            rom = cur_max - cur_min
            if rom >= eff_prom and cur_max - v >= eff_prom * 0.40:
                if i - last_rep_i >= min_gap_samples:
                    onset_i = min(min_idx, max_idx)
                    peak_i = max_idx if max_idx > onset_i else min(i - 1, onset_i + 1)
                    raw_cands.append(
                        RepEvent(
                            onset_s=round(onset_i / sample_rate_hz, 3),
                            peak_s=round(peak_i / sample_rate_hz, 3),
                            return_s=round(i / sample_rate_hz, 3),
                            completion_s=round(i / sample_rate_hz, 3),
                            rom=round(rom, 4),
                            confidence=round(min(0.99, rom / max(1e-6, dyn_range)), 3),
                        )
                    )
                    last_rep_i = i
                    looking_for_peak = False
                    cur_min = v
                    min_idx = i
        else:
            if v < cur_min:
                cur_min = v
                min_idx = i
            if v > cur_max:
                cur_max = v
                max_idx = i
            if v - cur_min >= eff_prom * 0.40:
                if raw_cands:
                    prev = raw_cands[-1]
                    comp_s = max(prev.return_s, round(min_idx / sample_rate_hz, 3))
                    raw_cands[-1] = RepEvent(
                        onset_s=prev.onset_s,
                        peak_s=prev.peak_s,
                        return_s=prev.return_s,
                        completion_s=comp_s,
                        rom=prev.rom,
                        confidence=prev.confidence,
                    )
                looking_for_peak = True
                cur_max = v
                max_idx = i
    if (
        looking_for_peak
        and (cur_max - cur_min) >= eff_prom
        and (cur_max - smooth[-1]) >= eff_prom * 0.15
        and (len(smooth) - 1 - last_rep_i) >= min_gap_samples
    ):
        onset_i = min(min_idx, max_idx)
        peak_i = max_idx if max_idx > onset_i else max(onset_i, len(smooth) - 1)
        end_s = round((len(smooth) - 1) / sample_rate_hz, 3)
        rom = cur_max - cur_min
        raw_cands.append(
            RepEvent(
                onset_s=round(onset_i / sample_rate_hz, 3),
                peak_s=round(peak_i / sample_rate_hz, 3),
                return_s=end_s,
                completion_s=end_s,
                rom=round(rom, 4),
                confidence=round(min(0.99, rom / max(1e-6, dyn_range)), 3),
            )
        )

    # Suppress overlapping events within 0.85 * min_gap_s keeping the larger-ROM candidate
    nms_cands: list[RepEvent] = []
    min_sep_s = 0.85 * min_gap_s
    for ev in raw_cands:
        if nms_cands and (ev.return_s - nms_cands[-1].return_s) < min_sep_s:
            if ev.rom > nms_cands[-1].rom:
                nms_cands[-1] = ev
        else:
            nms_cands.append(ev)

    if len(nms_cands) <= 2:
        return [ev.return_s for ev in nms_cands], 0, nms_cands

    roms_sorted = sorted(ev.rom for ev in nms_cands)
    upper_half = roms_sorted[len(roms_sorted) // 2 :]
    med_all = statistics.median(roms_sorted)
    ref_rom = upper_half[-1] if not upper_half else min(statistics.median(upper_half), 1.45 * med_all)
    if exercise_hint in (ExerciseKind.SQUAT, ExerciseKind.DEADLIFT):
        rom_floor = max(eff_prom * 0.85, 0.50 * ref_rom)
    elif exercise_hint in (ExerciseKind.BICEP_CURL, ExerciseKind.TRICEP_EXTENSION):
        rom_floor = max(eff_prom * 0.85, 0.45 * ref_rom)
    else:
        rom_floor = max(eff_prom * 0.85, 0.42 * ref_rom)
    kept_events = [ev for ev in nms_cands if ev.rom >= rom_floor]
    rejected = len(nms_cands) - len(kept_events)
    return [ev.return_s for ev in kept_events], rejected, kept_events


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
    exercise_hint: ExerciseKind | None = None,
) -> tuple[list[float], int]:
    """Return qualified rep timestamps and count of partial reps rejected."""
    reps, rejected, _ = _detect_rep_events_internal(
        ax, ay, az, gx_dps, gy_dps, gz_dps,
        sample_rate_hz=sample_rate_hz,
        min_prominence=min_prominence,
        min_period_s=min_period_s,
        exercise_hint=exercise_hint,
    )
    return reps, rejected


def detect_rep_events(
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
    exercise_hint: ExerciseKind | None = None,
) -> list[RepEvent]:
    """Return 4-phase (onset, peak, return, completion) repetition events with ROM and NMS filtering."""
    _, _, events = _detect_rep_events_internal(
        ax, ay, az, gx_dps, gy_dps, gz_dps,
        sample_rate_hz=sample_rate_hz,
        min_prominence=min_prominence,
        min_period_s=min_period_s,
        exercise_hint=exercise_hint,
    )
    return events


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
    exercise_hint: ExerciseKind | None = None,
) -> list[float]:
    """Return rep completion timestamps (seconds from start) with optional class conditioning."""
    reps, _ = _count_reps_detailed(
        ax, ay, az, gx_dps, gy_dps, gz_dps,
        sample_rate_hz=sample_rate_hz,
        min_prominence=min_prominence,
        min_period_s=min_period_s,
        exercise_hint=exercise_hint,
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
    strict_periodic_gate: bool = True,
    titan_bundle: TitanV2Bundle | None = None,
    session_id: str | None = None,
    revision: int = 1,
    provenance: str | None = None,
) -> GymWorkoutSummary:
    """Segment continuous IMU stream into discrete exercise sets, intra-set transitions & rest intervals."""
    if len(ax) != len(ay) or len(ax) != len(az):
        return GymWorkoutSummary(sets=[], rests=[], total_reps=0)
    # Resolve the channel route before taking any per-set slices.
    if any(axis is None or len(axis) < len(ax) for axis in (gx_dps, gy_dps, gz_dps)):
        gx_dps = gy_dps = gz_dps = None
    rep_times, partial_rejected = _count_reps_detailed(
        ax, ay, az, gx_dps, gy_dps, gz_dps, sample_rate_hz=sample_rate_hz
    )
    if len(rep_times) < min_reps_per_set:
        return GymWorkoutSummary(sets=[], rests=[], total_reps=0)

    t_bundle = titan_bundle if titan_bundle is not None else load_default_titan_v2_bundle()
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

    active_clusters = [cl for cl in split_clusters if len(cl) >= min_reps_per_set]
    effective_session_id = session_id if (session_id is not None and session_id != "") else f"gym-{int(round(start_unix * 1000.0))}"
    effective_revision = max(1, int(revision))
    effective_provenance = provenance if (provenance is not None and provenance != "") else source
    sets: list[ExerciseSetSegment] = []
    owned_sess_times: list[list[float]] = []
    accepted_clusters: list[list[float]] = []
    for cl_idx, cl in enumerate(active_clusters):
        i0 = max(0, int(round((cl[0] - 1.0) * sample_rate_hz)))
        i1 = min(len(ax), int(round((cl[-1] + 0.5) * sample_rate_hz)))
        w0_pad = max(0, i0 - int(round(1.5 * sample_rate_hz)))
        w1_pad = min(len(ax), i1 + int(round(1.5 * sample_rate_hz)))

        # Stage A + Stage E fast periodic-set gate BEFORE running expensive legacy/shadow classifiers
        seg_ax = ax[i0:i1]
        seg_ay = ay[i0:i1]
        seg_az = az[i0:i1]
        seg_gx = gx_dps[i0:i1] if gx_dps else None
        seg_gy = gy_dps[i0:i1] if gy_dps else None
        seg_gz = gz_dps[i0:i1] if gz_dps else None
        q_ok, _, _ = assess_r21_window_quality_v2(seg_ax, seg_ay, seg_az, seg_gx, seg_gy, seg_gz)
        e_cnt, e_meta = count_reps_physics_v2(
            ax[w0_pad:w1_pad],
            ay[w0_pad:w1_pad],
            az[w0_pad:w1_pad],
            gx_dps[w0_pad:w1_pad] if gx_dps else None,
            gy_dps[w0_pad:w1_pad] if gy_dps else None,
            gz_dps[w0_pad:w1_pad] if gz_dps else None,
            hz=sample_rate_hz,
            exercise_hint=None,
        )
        e_periodic = bool(e_meta.get("is_periodic_set", False))
        # Strict free-living daily clutter filter: reject non-periodic random arm bursts early
        if strict_periodic_gate and (q_ok or seg_gx is not None):
            short_coherent_ok = (
                len(cl) >= min_reps_per_set
                and e_cnt >= min_reps_per_set
                and e_meta.get("acf", 0.0) >= 0.55
                and e_meta.get("ibi_cv", 1.0) <= 0.30
                and (e_meta.get("dyn_rms", 0.0) >= 0.12 or e_meta.get("ang_rom_deg", 0.0) >= 22.0)
            )
            if not e_periodic and not short_coherent_ok:
                continue

        ex, conf = classify_exercise_window(
            seg_ax,
            seg_ay,
            seg_az,
            seg_gx,
            seg_gy,
            seg_gz,
        )
        sh_ex, sh_conf = classify_shadow_70d(
            seg_ax,
            seg_ay,
            seg_az,
            seg_gx,
            seg_gy,
            seg_gz,
            sample_rate_hz=sample_rate_hz,
        )
        cc_reps, cc_rej, cc_events = _detect_rep_events_internal(
            ax[w0_pad:w1_pad],
            ay[w0_pad:w1_pad],
            az[w0_pad:w1_pad],
            gx_dps[w0_pad:w1_pad] if gx_dps else None,
            gy_dps[w0_pad:w1_pad] if gy_dps else None,
            gz_dps[w0_pad:w1_pad] if gz_dps else None,
            sample_rate_hz=sample_rate_hz,
            exercise_hint=ex,
        )
        can_ex, can_conf = classify_canonical_shadow_56d(
            ax[i0:i1],
            ay[i0:i1],
            az[i0:i1],
            gx_dps[i0:i1] if gx_dps else None,
            gy_dps[i0:i1] if gy_dps else None,
            gz_dps[i0:i1] if gz_dps else None,
            sample_rate_hz=sample_rate_hz,
        )
        hier_fam, hier_ex, hier_conf = classify_hierarchical_shadow_65d(
            ax[i0:i1],
            ay[i0:i1],
            az[i0:i1],
            gx_dps[i0:i1] if gx_dps else None,
            gy_dps[i0:i1] if gy_dps else None,
            gz_dps[i0:i1] if gz_dps else None,
            sample_rate_hz=sample_rate_hz,
        )
        # Partition overlapping padding windows via half-open midpoint boundaries across adjacent sets
        win_lo_s = (i0 / sample_rate_hz) - 0.5
        win_hi_s = (i1 / sample_rate_hz) + 0.5
        s_lo = max(win_lo_s, 0.5 * (active_clusters[cl_idx - 1][-1] + cl[0])) if cl_idx > 0 else win_lo_s
        has_next = (cl_idx + 1) < len(active_clusters)
        s_hi = min(win_hi_s, 0.5 * (cl[-1] + active_clusters[cl_idx + 1][0])) if has_next else win_hi_s
        w0_s = w0_pad / sample_rate_hz
        cc_in_sess = [
            w0_s + t
            for t in cc_reps
            if (w0_s + t >= s_lo) and ((w0_s + t < s_hi) if has_next else (w0_s + t <= s_hi))
        ]
        cc_evs_in = [
            RepEvent(
                onset_s=round(start_unix + max(0.0, w0_s + ev.onset_s), 3),
                peak_s=round(start_unix + max(0.0, w0_s + ev.peak_s), 3),
                return_s=round(start_unix + max(0.0, w0_s + ev.return_s), 3),
                completion_s=round(start_unix + max(0.0, w0_s + ev.completion_s), 3),
                rom=ev.rom,
                confidence=ev.confidence,
            )
            for ev in cc_events
            if (w0_s + ev.return_s >= s_lo)
            and ((w0_s + ev.return_s < s_hi) if has_next else (w0_s + ev.return_s <= s_hi))
        ]
        # Global one-to-one boundary jitter reconciliation against previous set (< 0.35s apart)
        use_cc = len(cc_in_sess) >= min_reps_per_set and abs(len(cc_in_sess) - len(cl)) <= max(2, len(cl) // 2)
        curr_times = list(cc_in_sess if use_cc else cl)
        staged_prev_times = None
        staged_prev_seg = None
        if sets and owned_sess_times[-1] and curr_times:
            prev_cl = accepted_clusters[-1]
            prev_times = list(owned_sess_times[-1])
            prev_seg = sets[-1]
            while prev_times and curr_times and (curr_times[0] - prev_times[-1]) < 0.35:
                prev_leaked = prev_times[-1] > prev_cl[-1] + 0.15 and len(prev_times) > len(prev_cl)
                curr_leaked = curr_times[0] < cl[0] - 0.15 and len(curr_times) > len(cl)
                drop_prev = prev_leaked or (
                    not curr_leaked
                    and abs(curr_times[0] - cl[0]) < abs(prev_times[-1] - prev_cl[-1])
                )
                if drop_prev and len(prev_times) > 1:
                    prev_times.pop()
                    n_prev = len(prev_times)
                    prev_seg = replace(
                        prev_seg,
                        rep_count=n_prev,
                        observed_single_wrist_reps=n_prev,
                        inferred_alternating_total_reps=(2 * n_prev if prev_seg.unilateral_alternating else None),
                        rep_events=prev_seg.rep_events[:-1] if prev_seg.rep_events else (),
                    )
                    staged_prev_times = prev_times
                    staged_prev_seg = prev_seg
                elif len(curr_times) > 1:
                    curr_times.pop(0)
                    if use_cc and cc_evs_in:
                        cc_evs_in.pop(0)
                else:
                    break
        rep_cnt = len(curr_times)
        rej_cnt = max(partial_rejected if cl_idx == 0 else 0, cc_rej if use_cc else 0)
        is_alt = False
        if use_cc and len(cc_evs_in) >= 3 and (ex in _ROTATIONAL_EXERCISES or hier_fam == ExerciseFamily.ROTATIONAL_ISOLATION):
            cycles_s = [cc_evs_in[k].return_s - cc_evs_in[k - 1].return_s for k in range(1, len(cc_evs_in))]
            act_s = [
                min(max(0.1, ev.return_s - ev.onset_s), 2.5 * max(0.1, ev.return_s - ev.peak_s))
                for ev in cc_evs_in
            ]
            mean_cycle = max(0.1, statistics.fmean(cycles_s))
            mean_act = statistics.fmean(act_s)
            dwell_s = max(0.0, mean_cycle - mean_act)
            duty = mean_act / mean_cycle
            is_alt = duty < 0.55 and dwell_s >= 0.85

        # Stage D (TITAN V2) + hint-refined Stage E verification on surviving sets
        t_v2_ex: str | None = None
        t_v2_conf: float | None = None
        t_v2_cands: tuple[tuple[str, float], ...] = ()
        if q_ok and t_bundle is not None:
            g_mod = t_bundle.gym_6axis if (seg_gx is not None and seg_gy is not None and seg_gz is not None) else t_bundle.gym_accel
            if g_mod is not None:
                fv = extract_titan_gym_features_v2(
                    seg_ax, seg_ay, seg_az, seg_gx, seg_gy, seg_gz,
                    sample_rate_hz=sample_rate_hz,
                    orientation_mode=OrientationMode.WRIST_STANDARD,
                )
                pred = score_titan_forest_v2(fv, g_mod)
                t_v2_cands = tuple((c.label, round(c.probability, 4)) for c in pred.top_candidates)
                if pred.accepted_label is not None:
                    t_v2_ex = pred.accepted_label
                    t_v2_conf = round(pred.probability, 4)

        e_cnt, e_meta = count_reps_physics_v2(
            ax[w0_pad:w1_pad],
            ay[w0_pad:w1_pad],
            az[w0_pad:w1_pad],
            gx_dps[w0_pad:w1_pad] if gx_dps else None,
            gy_dps[w0_pad:w1_pad] if gy_dps else None,
            gz_dps[w0_pad:w1_pad] if gz_dps else None,
            hz=sample_rate_hz,
            exercise_hint=(t_v2_ex or ex.value),
        )
        e_periodic = bool(e_meta.get("is_periodic_set", False))
        # Re-check strict gate against post-CC rep_cnt + hint-refined Stage E metrics
        if strict_periodic_gate and (q_ok or seg_gx is not None):
            short_coherent_ok = (
                rep_cnt >= min_reps_per_set
                and e_cnt >= min_reps_per_set
                and e_meta.get("acf", 0.0) >= 0.55
                and e_meta.get("ibi_cv", 1.0) <= 0.30
                and (e_meta.get("dyn_rms", 0.0) >= 0.12 or e_meta.get("ang_rom_deg", 0.0) >= 22.0)
            )
            if not e_periodic and not short_coherent_ok:
                continue

        if staged_prev_seg is not None and staged_prev_times is not None:
            sets[-1] = staged_prev_seg
            owned_sess_times[-1] = staged_prev_times
        owned_sess_times.append(curr_times)
        accepted_clusters.append(cl)
        set_start_unix = round(start_unix + max(0.0, cl[0] - 1.0), 2)
        set_end_unix = round(start_unix + cl[-1], 2)
        set_start_ms = int(round((start_unix + max(0.0, cl[0] - 1.0)) * 100.0)) * 10
        set_end_ms = int(round((start_unix + cl[-1]) * 100.0)) * 10
        sets.append(
            ExerciseSetSegment(
                start_unix=set_start_unix,
                end_unix=set_end_unix,
                exercise=ex,
                rep_count=rep_cnt,
                confidence=conf,
                source=source,
                partial_reps_rejected=rej_cnt,
                shadow_70d_exercise=sh_ex,
                shadow_70d_confidence=sh_conf,
                shadow_canonical_exercise=can_ex,
                shadow_canonical_confidence=can_conf,
                shadow_family=hier_fam,
                shadow_hierarchical_exercise=hier_ex,
                shadow_hierarchical_confidence=hier_conf,
                unilateral_alternating=is_alt,
                observed_single_wrist_reps=rep_cnt,
                inferred_alternating_total_reps=(2 * rep_cnt if is_alt else None),
                rep_events=tuple(cc_evs_in if use_cc else ()),
                titan_v2_exercise=t_v2_ex,
                titan_v2_confidence=t_v2_conf,
                titan_v2_top_candidates=t_v2_cands,
                stage_e_rep_count=e_cnt,
                stage_e_channel=e_meta.get("channel"),
                stage_e_periodic_set=e_periodic,
                set_id=f"set-{set_start_ms}-{set_end_ms}",
                session_id=effective_session_id,
                revision=effective_revision,
                provenance=effective_provenance,
            )
        )

    rests: list[RestSegment] = []
    for i in range(1, len(sets)):
        curr_end = sets[i - 1].end_unix
        next_start = sets[i].start_unix
        dur = round(next_start - curr_end, 2)
        if dur >= 10.0:
            is_true_rest = True
            if gx_dps and gy_dps and gz_dps:
                r0 = int(round((curr_end - start_unix) * sample_rate_hz))
                r1 = int(round((next_start - start_unix) * sample_rate_hz))
                if 0 <= r0 < r1 <= len(gx_dps) and r1 <= len(gy_dps) and r1 <= len(gz_dps):
                    g_rms = math.sqrt(
                        statistics.fmean(g * g for g in gx_dps[r0:r1])
                        + statistics.fmean(g * g for g in gy_dps[r0:r1])
                        + statistics.fmean(g * g for g in gz_dps[r0:r1])
                    )
                    is_true_rest = g_rms < 18.0
            if is_true_rest:
                rests.append(RestSegment(start_unix=curr_end, end_unix=next_start, duration_seconds=dur))

    return GymWorkoutSummary(sets=sets, rests=rests, total_reps=sum(s.rep_count for s in sets))


def _normalized_identity_token(value: str | None) -> str:
    return value.strip() if value else ""


def _shadow_gym_identity_key(session_id: str, set_id: str) -> str:
    # Match the Swift writer. NUL concatenation is ambiguous even when
    # Python's SQLite bind does preserve every byte.
    session = base64.b64encode(session_id.encode("utf-8")).decode("ascii")
    identity = base64.b64encode(set_id.encode("utf-8")).decode("ascii")
    return f"id:v1:{session}:{identity}"


def _shadow_source_priority(source: str) -> int:
    low = source.lower()
    if "r21" in low:
        return 2
    if "r22" in low:
        return 1
    return 0


def _shadow_provenance_priority(provenance: str | None, source: str) -> int:
    raw = (provenance.strip() if provenance and provenance.strip() else source.strip()).lower()
    if any(tok in raw for tok in ("user", "manual", "authoritative")):
        return 3
    if "r21" in raw:
        return 2
    if "r22" in raw:
        return 1
    return 0


def _shadow_sets_match(existing: ExerciseSetSegment, cand: ExerciseSetSegment) -> bool:
    ex_id = _normalized_identity_token(existing.set_id)
    cand_id = _normalized_identity_token(cand.set_id)
    ex_sess = _normalized_identity_token(existing.session_id)
    cand_sess = _normalized_identity_token(cand.session_id)
    if ex_id and cand_id:
        return ex_sess == cand_sess and ex_id == cand_id
    if ex_sess and cand_sess and ex_sess != cand_sess:
        return False
    if abs(existing.start_unix - cand.start_unix) > 3.0:
        return False
    if existing.exercise != cand.exercise and (
        existing.exercise != ExerciseKind.UNKNOWN and cand.exercise != ExerciseKind.UNKNOWN
    ):
        return False
    overlap = min(existing.end_unix, cand.end_unix) - max(existing.start_unix, cand.start_unix)
    min_dur = min(max(0.0, existing.end_unix - existing.start_unix), max(0.0, cand.end_unix - cand.start_unix))
    if min_dur > 0.0:
        return overlap >= 0.5 * min_dur
    return abs(existing.start_unix - cand.start_unix) <= 1.0 and abs(existing.end_unix - cand.end_unix) <= 1.0


def _should_replace_shadow_set(existing: ExerciseSetSegment, cand: ExerciseSetSegment, authoritative: bool) -> bool:
    ex_id = _normalized_identity_token(existing.set_id)
    cand_id = _normalized_identity_token(cand.set_id)
    ex_prov = _shadow_provenance_priority(existing.provenance, existing.source)
    cand_prov = _shadow_provenance_priority(cand.provenance, cand.source)

    if ex_id and not cand_id and existing.revision is not None:
        return False

    if existing.revision is not None or cand.revision is not None:
        if existing.revision is not None:
            if cand.revision is None:
                return False
            if cand.revision < existing.revision:
                return False
            if cand.revision == existing.revision:
                return cand_prov > ex_prov
            if not authoritative and cand_prov < ex_prov:
                return False
            return True
        assert cand.revision is not None
        if cand.revision <= 0 and not authoritative:
            return False
        if not authoritative and cand_prov < ex_prov:
            return False
        return True

    if authoritative:
        return True
    if existing.exercise == ExerciseKind.UNKNOWN and cand.exercise != ExerciseKind.UNKNOWN:
        return True
    if existing.exercise != ExerciseKind.UNKNOWN and cand.exercise == ExerciseKind.UNKNOWN:
        return False
    if cand_prov != ex_prov:
        return cand_prov > ex_prov
    if cand.confidence > existing.confidence + 1e-6:
        return True
    if cand.confidence < existing.confidence - 1e-6:
        return False
    cand_dur = max(0.0, cand.end_unix - cand.start_unix)
    ex_dur = max(0.0, existing.end_unix - existing.start_unix)
    if cand_dur > ex_dur + 0.5:
        return True
    if cand_dur < ex_dur - 0.5:
        return False
    return False


def merge_shadow_gym_sets(
    existing: Sequence[ExerciseSetSegment],
    candidates: Sequence[ExerciseSetSegment],
    *,
    authoritative: bool = False,
) -> list[ExerciseSetSegment]:
    """Merge incoming shadow gym sets into stored rows without discarding lower-count corrections or distinct adjacent exercises."""
    merged = list(existing)
    for cand in candidates:
        match_idx = next((idx for idx, row in enumerate(merged) if _shadow_sets_match(row, cand)), None)
        if match_idx is None:
            merged.append(cand)
        elif _should_replace_shadow_set(merged[match_idx], cand, authoritative):
            merged[match_idx] = cand
    merged.sort(key=lambda r: (r.start_unix, r.exercise.value, r.session_id or "", r.set_id or ""))
    return merged


def _encode_shadow_set_payload(seg: ExerciseSetSegment) -> bytes:
    payload = {
        "startUnix": seg.start_unix,
        "endUnix": seg.end_unix,
        "exercise": seg.exercise.value,
        "repCount": seg.rep_count,
        "confidence": seg.confidence,
        "source": seg.source,
        "partialRepsRejected": seg.partial_reps_rejected,
        "shadow70DExercise": seg.shadow_70d_exercise.value if seg.shadow_70d_exercise else None,
        "shadow70DConfidence": seg.shadow_70d_confidence,
        "shadowCanonicalExercise": seg.shadow_canonical_exercise.value if seg.shadow_canonical_exercise else None,
        "shadowCanonicalConfidence": seg.shadow_canonical_confidence,
        "shadowFamily": seg.shadow_family.value if seg.shadow_family else None,
        "shadowHierarchicalExercise": seg.shadow_hierarchical_exercise.value if seg.shadow_hierarchical_exercise else None,
        "shadowHierarchicalConfidence": seg.shadow_hierarchical_confidence,
        "unilateralAlternating": seg.unilateral_alternating,
        "observedSingleWristReps": seg.observed_single_wrist_reps,
        "inferredAlternatingTotalReps": seg.inferred_alternating_total_reps,
        "titanV2Exercise": seg.titan_v2_exercise,
        "titanV2Confidence": seg.titan_v2_confidence,
        "titanV2TopCandidates": [[lbl, pr] for lbl, pr in seg.titan_v2_top_candidates],
        "stageERepCount": seg.stage_e_rep_count,
        "stageEChannel": seg.stage_e_channel,
        "stageEPeriodicSet": seg.stage_e_periodic_set,
        "setID": seg.set_id,
        "sessionID": seg.session_id,
        "revision": seg.revision,
        "provenance": seg.provenance,
        "repEvents": [
            {
                "onsetS": ev.onset_s,
                "peakS": ev.peak_s,
                "returnS": ev.return_s,
                "completionS": ev.completion_s,
                "rom": ev.rom,
                "confidence": ev.confidence,
            }
            for ev in seg.rep_events
        ],
    }
    return json.dumps(payload, separators=(",", ":")).encode("utf-8")


def _decode_shadow_set_payload(blob: bytes | str) -> ExerciseSetSegment:
    raw = json.loads(blob.decode("utf-8") if isinstance(blob, (bytes, bytearray)) else blob)
    raw_rev = raw.get("revision")
    return ExerciseSetSegment(
        start_unix=float(raw["startUnix"]),
        end_unix=float(raw["endUnix"]),
        exercise=ExerciseKind(raw["exercise"]),
        rep_count=int(raw["repCount"]),
        confidence=float(raw["confidence"]),
        source=str(raw["source"]),
        partial_reps_rejected=int(raw.get("partialRepsRejected", 0)),
        shadow_70d_exercise=ExerciseKind(raw["shadow70DExercise"]) if raw.get("shadow70DExercise") else None,
        shadow_70d_confidence=raw.get("shadow70DConfidence"),
        shadow_canonical_exercise=ExerciseKind(raw["shadowCanonicalExercise"]) if raw.get("shadowCanonicalExercise") else None,
        shadow_canonical_confidence=raw.get("shadowCanonicalConfidence"),
        shadow_family=ExerciseFamily(raw["shadowFamily"]) if raw.get("shadowFamily") else None,
        shadow_hierarchical_exercise=ExerciseKind(raw["shadowHierarchicalExercise"]) if raw.get("shadowHierarchicalExercise") else None,
        shadow_hierarchical_confidence=raw.get("shadowHierarchicalConfidence"),
        unilateral_alternating=bool(raw.get("unilateralAlternating", False)),
        observed_single_wrist_reps=int(raw.get("observedSingleWristReps", raw["repCount"])),
        inferred_alternating_total_reps=raw.get("inferredAlternatingTotalReps"),
        titan_v2_exercise=raw.get("titanV2Exercise"),
        titan_v2_confidence=raw.get("titanV2Confidence"),
        titan_v2_top_candidates=tuple((str(item[0]), float(item[1])) for item in raw.get("titanV2TopCandidates", ()) if len(item) == 2),
        stage_e_rep_count=raw.get("stageERepCount"),
        stage_e_channel=raw.get("stageEChannel"),
        stage_e_periodic_set=raw.get("stageEPeriodicSet"),
        set_id=raw.get("setID"),
        session_id=raw.get("sessionID"),
        revision=int(raw_rev) if raw_rev is not None else None,
        provenance=raw.get("provenance"),
        rep_events=tuple(
            RepEvent(
                onset_s=float(ev["onsetS"]),
                peak_s=float(ev["peakS"]),
                return_s=float(ev["returnS"]),
                completion_s=float(ev["completionS"]),
                rom=float(ev["rom"]),
                confidence=float(ev["confidence"]),
            )
            for ev in raw.get("repEvents", ())
        ),
    )


def ensure_shadow_gym_set_table(conn: sqlite3.Connection) -> None:
    """Create or safely migrate SQLite shadow_gym_set table preserving primary key and identity columns."""
    cur = conn.execute("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'shadow_gym_set'")
    try:
        row = cur.fetchone()
    finally:
        cur.close()
    if row is None:
        conn.execute(
            "CREATE TABLE IF NOT EXISTS shadow_gym_set ("
            "source TEXT NOT NULL, start_unix INTEGER NOT NULL, exercise TEXT NOT NULL, payload BLOB NOT NULL, "
            "session_id TEXT NOT NULL DEFAULT '', set_id TEXT NOT NULL DEFAULT '', "
            "revision INTEGER NOT NULL DEFAULT 0, provenance TEXT NOT NULL DEFAULT '', "
            "PRIMARY KEY(source, start_unix, exercise)) WITHOUT ROWID"
        )
        conn.execute(
            "CREATE INDEX IF NOT EXISTS shadow_gym_set_identity_idx ON shadow_gym_set(source, session_id, set_id)"
        )
    else:
        ddl = (row[0] or "").lower().replace(" ", "")
        if "primarykey(source,start_unix,exercise)" not in ddl:
            conn.execute("ALTER TABLE shadow_gym_set RENAME TO shadow_gym_set_legacy")
            conn.execute(
                "CREATE TABLE shadow_gym_set ("
                "source TEXT NOT NULL, start_unix INTEGER NOT NULL, exercise TEXT NOT NULL, payload BLOB NOT NULL, "
                "session_id TEXT NOT NULL DEFAULT '', set_id TEXT NOT NULL DEFAULT '', "
                "revision INTEGER NOT NULL DEFAULT 0, provenance TEXT NOT NULL DEFAULT '', "
                "PRIMARY KEY(source, start_unix, exercise)) WITHOUT ROWID"
            )
            conn.execute(
                "INSERT OR IGNORE INTO shadow_gym_set (source, start_unix, exercise, payload) "
                "SELECT source, start_unix, exercise, payload FROM shadow_gym_set_legacy"
            )
            conn.execute("DROP TABLE shadow_gym_set_legacy")
        cols = {r[1] for r in conn.execute("PRAGMA table_info(shadow_gym_set)").fetchall()}
        added_identity_cols = False
        for col_name, col_def in (
            ("session_id", "TEXT NOT NULL DEFAULT ''"),
            ("set_id", "TEXT NOT NULL DEFAULT ''"),
            ("revision", "INTEGER NOT NULL DEFAULT 0"),
            ("provenance", "TEXT NOT NULL DEFAULT ''"),
        ):
            if col_name not in cols:
                conn.execute(f"ALTER TABLE shadow_gym_set ADD COLUMN {col_name} {col_def}")
                added_identity_cols = True
        if added_identity_cols:
            legacy_rows = conn.execute(
                "SELECT source, start_unix, exercise, payload FROM shadow_gym_set"
            ).fetchall()
            for src_val, su_val, ex_val, blob in legacy_rows:
                seg = _decode_shadow_set_payload(blob)
                sess_val = _normalized_identity_token(seg.session_id)
                sid_val = _normalized_identity_token(seg.set_id)
                rev_val = seg.revision if seg.revision is not None else 0
                prov_val = _normalized_identity_token(seg.provenance) or seg.source
                if sess_val or sid_val or rev_val or prov_val:
                    conn.execute(
                        "UPDATE shadow_gym_set SET session_id = ?, set_id = ?, revision = ?, provenance = ? "
                        "WHERE source = ? AND start_unix = ? AND exercise = ?",
                        (sess_val, sid_val, rev_val, prov_val, src_val, su_val, ex_val),
                    )
        conn.execute(
            "CREATE INDEX IF NOT EXISTS shadow_gym_set_identity_idx ON shadow_gym_set(source, session_id, set_id)"
        )
    conn.execute(
        "CREATE TABLE IF NOT EXISTS shadow_gym_set_overflow ("
        "source TEXT NOT NULL, start_unix INTEGER NOT NULL, exercise TEXT NOT NULL, identity_key TEXT NOT NULL, "
        "payload BLOB NOT NULL, session_id TEXT NOT NULL DEFAULT '', set_id TEXT NOT NULL DEFAULT '', "
        "revision INTEGER NOT NULL DEFAULT 0, provenance TEXT NOT NULL DEFAULT '', "
        "PRIMARY KEY(source, start_unix, exercise, identity_key)) WITHOUT ROWID"
    )
    conn.execute(
        "CREATE INDEX IF NOT EXISTS shadow_gym_set_overflow_identity_idx ON shadow_gym_set_overflow(source, session_id, set_id)"
    )


def persist_shadow_gym_sets(
    conn: sqlite3.Connection,
    source: str,
    sets: Sequence[ExerciseSetSegment],
    *,
    authoritative: bool = False,
) -> None:
    """Persist shadow gym sets transactionally in parity with HistoryDatabase.persistShadowGymSets."""
    if not source or not sets:
        return
    ensure_shadow_gym_set_table(conn)
    min_win = int(max(0.0, min(s.start_unix for s in sets) - 60.0))
    max_win = int(max(s.end_unix for s in sets) + 60.0)
    identity_keys = sorted(
        {
            (_normalized_identity_token(s.session_id), _normalized_identity_token(s.set_id))
            for s in sets
            if _normalized_identity_token(s.set_id)
        }
    )
    with conn:
        seen_slots: set[tuple[str, int, str, str]] = set()
        existing: list[ExerciseSetSegment] = []
        extra_buckets: set[tuple[int, str]] = set()

        def _append_row(tag: str, su_val: int, ex_val: str, ident_key: str, blob: bytes | str) -> None:
            slot = (tag, int(su_val), str(ex_val), ident_key)
            if slot not in seen_slots:
                seen_slots.add(slot)
                existing.append(_decode_shadow_set_payload(blob))

        for su_val, ex_val, blob in conn.execute(
            "SELECT start_unix, exercise, payload FROM shadow_gym_set WHERE source = ? AND start_unix BETWEEN ? AND ? ORDER BY start_unix ASC, exercise ASC",
            (source, min_win, max_win),
        ).fetchall():
            _append_row("p", su_val, ex_val, "", blob)

        for su_val, ex_val, ident_key, blob in conn.execute(
            "SELECT start_unix, exercise, identity_key, payload FROM shadow_gym_set_overflow WHERE source = ? AND start_unix BETWEEN ? AND ? ORDER BY start_unix ASC, exercise ASC, identity_key ASC",
            (source, min_win, max_win),
        ).fetchall():
            _append_row("o", su_val, ex_val, str(ident_key), blob)

        for sess_id, sid in identity_keys:
            # Older Swift metadata used C-string binds. A legacy prefix hit
            # is only a candidate; qualify against the original JSON identity.
            lookups = {(sess_id, sid), (sess_id.split("\0", 1)[0], sid.split("\0", 1)[0])}
            for lookup_session, lookup_set in sorted(lookups):
                for table in ("shadow_gym_set", "shadow_gym_set_overflow"):
                    for su_val, ex_val, blob in conn.execute(
                        f"SELECT start_unix, exercise, payload FROM {table} WHERE source = ? AND session_id = ? AND set_id = ?",
                        (source, lookup_session, lookup_set),
                    ).fetchall():
                        row = _decode_shadow_set_payload(blob)
                        if (_normalized_identity_token(row.session_id), _normalized_identity_token(row.set_id)) == (sess_id, sid):
                            extra_buckets.add((int(su_val), str(ex_val)))

        for su_val, ex_val in sorted(extra_buckets):
            for row_su, row_ex, blob in conn.execute(
                "SELECT start_unix, exercise, payload FROM shadow_gym_set WHERE source = ? AND start_unix = ? AND exercise = ?",
                (source, su_val, ex_val),
            ).fetchall():
                _append_row("p", row_su, row_ex, "", blob)
            for row_su, row_ex, ident_key, blob in conn.execute(
                "SELECT start_unix, exercise, identity_key, payload FROM shadow_gym_set_overflow WHERE source = ? AND start_unix = ? AND exercise = ?",
                (source, su_val, ex_val),
            ).fetchall():
                _append_row("o", row_su, row_ex, str(ident_key), blob)

        merged = merge_shadow_gym_sets(existing, sets, authoritative=authoritative)
        conn.execute(
            "DELETE FROM shadow_gym_set WHERE source = ? AND start_unix BETWEEN ? AND ?",
            (source, min_win, max_win),
        )
        conn.execute(
            "DELETE FROM shadow_gym_set_overflow WHERE source = ? AND start_unix BETWEEN ? AND ?",
            (source, min_win, max_win),
        )
        for su_val, ex_val in sorted(extra_buckets):
            conn.execute(
                "DELETE FROM shadow_gym_set WHERE source = ? AND start_unix = ? AND exercise = ?",
                (source, su_val, ex_val),
            )
            conn.execute(
                "DELETE FROM shadow_gym_set_overflow WHERE source = ? AND start_unix = ? AND exercise = ?",
                (source, su_val, ex_val),
            )

        primary_rows = []
        overflow_rows = []
        seen_buckets: set[tuple[int, str]] = set()
        for idx, row in enumerate(merged):
            su_int = int(round(row.start_unix))
            ex_str = row.exercise.value
            bucket = (su_int, ex_str)
            payload_blob = _encode_shadow_set_payload(row)
            sess_val = _normalized_identity_token(row.session_id)
            sid_val = _normalized_identity_token(row.set_id)
            rev_val = row.revision if row.revision is not None else 0
            prov_val = _normalized_identity_token(row.provenance) or row.source
            if bucket not in seen_buckets:
                seen_buckets.add(bucket)
                primary_rows.append((source, su_int, ex_str, payload_blob, sess_val, sid_val, rev_val, prov_val))
            else:
                ident_key = _shadow_gym_identity_key(sess_val, sid_val) if sid_val else f"anon:{idx}"
                overflow_rows.append((source, su_int, ex_str, ident_key, payload_blob, sess_val, sid_val, rev_val, prov_val))

        if primary_rows:
            conn.executemany(
                "INSERT INTO shadow_gym_set "
                "(source, start_unix, exercise, payload, session_id, set_id, revision, provenance) "
                "VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                primary_rows,
            )
        if overflow_rows:
            conn.executemany(
                "INSERT INTO shadow_gym_set_overflow "
                "(source, start_unix, exercise, identity_key, payload, session_id, set_id, revision, provenance) "
                "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                overflow_rows,
            )


def query_shadow_gym_sets(
    conn: sqlite3.Connection,
    source: str,
    *,
    limit: int = 128,
    before_start_unix: int | None = None,
    before_exercise: ExerciseKind | None = None,
    before_session_id: str | None = None,
    before_set_id: str | None = None,
) -> list[ExerciseSetSegment]:
    """Query persisted shadow gym sets ascending by (start_unix, exercise, session_id, set_id) with keyset pagination."""
    if not source:
        return []
    ensure_shadow_gym_set_table(conn)
    page_limit = max(1, min(limit, 256))
    if before_start_unix is not None and before_exercise is not None:
        su_cur = int(before_start_unix)
        ex_cur = before_exercise.value
        if before_session_id is not None or before_set_id is not None:
            sess_cur = _normalized_identity_token(before_session_id)
            sid_cur = _normalized_identity_token(before_set_id)
            rows = conn.execute(
                "SELECT payload FROM ("
                "  SELECT start_unix, exercise, session_id, set_id, payload FROM shadow_gym_set WHERE source = ? "
                "  UNION ALL "
                "  SELECT start_unix, exercise, session_id, set_id, payload FROM shadow_gym_set_overflow WHERE source = ?"
                ") WHERE (start_unix < ? OR (start_unix = ? AND (exercise < ? OR (exercise = ? AND (session_id < ? OR (session_id = ? AND set_id < ?)))))) "
                "ORDER BY start_unix DESC, exercise DESC, session_id DESC, set_id DESC LIMIT ?",
                (source, source, su_cur, su_cur, ex_cur, ex_cur, sess_cur, sess_cur, sid_cur, page_limit),
            ).fetchall()
        else:
            rows = conn.execute(
                "SELECT payload FROM ("
                "  SELECT start_unix, exercise, session_id, set_id, payload FROM shadow_gym_set WHERE source = ? "
                "  UNION ALL "
                "  SELECT start_unix, exercise, session_id, set_id, payload FROM shadow_gym_set_overflow WHERE source = ?"
                ") WHERE (start_unix < ? OR (start_unix = ? AND exercise < ?)) "
                "ORDER BY start_unix DESC, exercise DESC, session_id DESC, set_id DESC LIMIT ?",
                (source, source, su_cur, su_cur, ex_cur, page_limit),
            ).fetchall()
    else:
        upper = (int(before_start_unix) - 1) if before_start_unix is not None else (2**63 - 1)
        rows = conn.execute(
            "SELECT payload FROM ("
            "  SELECT start_unix, exercise, session_id, set_id, payload FROM shadow_gym_set WHERE source = ? AND start_unix <= ? "
            "  UNION ALL "
            "  SELECT start_unix, exercise, session_id, set_id, payload FROM shadow_gym_set_overflow WHERE source = ? AND start_unix <= ?"
            ") ORDER BY start_unix DESC, exercise DESC, session_id DESC, set_id DESC LIMIT ?",
            (source, upper, source, upper, page_limit),
        ).fetchall()
    out = [_decode_shadow_set_payload(r[0]) for r in rows]
    out.reverse()
    return out


# ---------------------------------------------------------------------------
# Lab V8 — Stationary-Hand Features & Independent Biomechanical Hierarchy
# (Additive shadow-ready API; existing production classifiers unchanged.)
# ---------------------------------------------------------------------------


class BiomechanicalFamily(str, Enum):
    HORIZONTAL_PUSH = "horizontal_push"
    VERTICAL_PUSH = "vertical_push"
    HORIZONTAL_PULL = "horizontal_pull"
    VERTICAL_PULL = "vertical_pull"
    ELBOW_FLEXION_EXTENSION = "elbow_flexion_extension"
    SHOULDER_ISOLATION = "shoulder_isolation"
    LOWER_BODY_COMPOUND = "lower_body_compound"
    ISOMETRIC_STATIC = "isometric_static"
    STATIONARY_REST = "stationary_rest"
    UNKNOWN = "unknown"


_BIOMECH_FAMILY_MAP: dict[ExerciseKind, BiomechanicalFamily] = {
    ExerciseKind.BENCH_PRESS: BiomechanicalFamily.HORIZONTAL_PUSH,
    ExerciseKind.CHEST_PRESS: BiomechanicalFamily.HORIZONTAL_PUSH,
    ExerciseKind.PUSH_UP: BiomechanicalFamily.HORIZONTAL_PUSH,
    ExerciseKind.SHOULDER_PRESS: BiomechanicalFamily.VERTICAL_PUSH,
    ExerciseKind.DUMBBELL_ROW: BiomechanicalFamily.HORIZONTAL_PULL,
    ExerciseKind.PULL_UP: BiomechanicalFamily.VERTICAL_PULL,
    ExerciseKind.BICEP_CURL: BiomechanicalFamily.ELBOW_FLEXION_EXTENSION,
    ExerciseKind.TRICEP_EXTENSION: BiomechanicalFamily.ELBOW_FLEXION_EXTENSION,
    ExerciseKind.LATERAL_RAISE: BiomechanicalFamily.SHOULDER_ISOLATION,
    ExerciseKind.SQUAT: BiomechanicalFamily.LOWER_BODY_COMPOUND,
    ExerciseKind.DEADLIFT: BiomechanicalFamily.LOWER_BODY_COMPOUND,
    ExerciseKind.LUNGE: BiomechanicalFamily.LOWER_BODY_COMPOUND,
    ExerciseKind.UNKNOWN: BiomechanicalFamily.UNKNOWN,
}


def biomechanical_family(kind: ExerciseKind) -> BiomechanicalFamily:
    return _BIOMECH_FAMILY_MAP.get(kind, BiomechanicalFamily.UNKNOWN)


class StationaryHandState(str, Enum):
    DYNAMIC_EXERCISE = "dynamic_exercise"
    LOW_AMP_PERIODIC = "low_amp_periodic"
    ISOMETRIC_STATIC_HOLD = "isometric_static_hold"
    STATIONARY_REST = "stationary_rest"
    UNAVAILABLE = "unavailable"


@dataclass(frozen=True)
class StationaryHandFeatures:
    dyn_rms_g: float
    p95_dyn_g: float
    jerk_rms_g_per_s: float
    tilt_std: float
    pca_linearity_1d: float
    gyro_rms_dps: float
    gyro_dispersion_ratio: float
    micro_tremor_ratio: float
    low_amp_acf_peak: float
    low_amp_period_s: float
    low_amp_snr: float
    par_perp_diff: float
    u1_grav_align: float
    rot_lin_ratio: float
    hr_delta_bpm: float | None
    has_gyro: bool
    has_usable_motion: bool

    def as_vector(self) -> list[float]:
        # An unavailable window is not a zero-filled model observation.
        if not self.has_usable_motion:
            return []
        return [
            self.dyn_rms_g,
            self.p95_dyn_g,
            self.jerk_rms_g_per_s,
            self.tilt_std,
            self.pca_linearity_1d,
            self.gyro_rms_dps / 140.0,
            min(6.0, self.gyro_dispersion_ratio),
            min(4.0, self.micro_tremor_ratio),
            self.low_amp_acf_peak,
            self.low_amp_period_s / 4.5,
            min(8.0, self.low_amp_snr),
            self.par_perp_diff,
            self.u1_grav_align,
            min(4.0, self.rot_lin_ratio),
        ]


def _goertzel_band_power(sig: Sequence[float], hz: float, f_lo: float, f_hi: float) -> float:
    n = len(sig)
    if n < 12 or f_hi >= 0.48 * hz or f_hi <= f_lo:
        return 0.0
    m = statistics.fmean(sig)
    c = [v - m for v in sig]
    power = 0.0
    for k in range(4):
        f = f_lo + (f_hi - f_lo) * (k / 3.0)
        w = 2.0 * math.pi * f / hz
        coeff = 2.0 * math.cos(w)
        s1 = 0.0
        s2 = 0.0
        for x in c:
            s0 = x + coeff * s1 - s2
            s2 = s1
            s1 = s0
        power += s1 * s1 + s2 * s2 - coeff * s1 * s2
    return max(0.0, power / (4.0 * max(1, n)))


def extract_stationary_hand_features(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    sample_rate_hz: float = 50.0,
    hr_bpm: float | None = None,
    resting_hr_bpm: float | None = None,
) -> StationaryHandFeatures:
    """Extract 14-D stationary-hand, machine-linearity, micro-tremor, and biomechanical orientation features."""
    hr_delta = (hr_bpm - resting_hr_bpm) if (hr_bpm is not None and resting_hr_bpm is not None) else None
    n = min(len(ax), len(ay), len(az))
    if hr_delta is not None and not math.isfinite(hr_delta):
        hr_delta = None
    if (
        n < 12
        or not math.isfinite(sample_rate_hz)
        or not 0.0 < sample_rate_hz < 2**63
        or not all(math.isfinite(v) for axis in (ax, ay, az) for v in axis[:n])
        or not any(v != 0.0 for axis in (ax, ay, az) for v in axis[:n])
    ):
        return StationaryHandFeatures(
            0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, hr_delta, False, False
        )

    mx = statistics.fmean(ax[:n])
    my = statistics.fmean(ay[:n])
    mz = statistics.fmean(az[:n])
    gm = max(1e-6, math.sqrt(mx * mx + my * my + mz * mz))
    eg = (mx / gm, my / gm, mz / gm)

    dx = [ax[i] - mx for i in range(n)]
    dy = [ay[i] - my for i in range(n)]
    dz = [az[i] - mz for i in range(n)]

    mags = sorted(math.sqrt(dx[i] ** 2 + dy[i] ** 2 + dz[i] ** 2) for i in range(n))
    dyn_rms = math.sqrt(statistics.fmean(v * v for v in mags))
    p95_dyn = mags[min(n - 1, int(0.95 * n))]

    jerk_sq = [
        (dx[i] - dx[i - 1]) ** 2 + (dy[i] - dy[i - 1]) ** 2 + (dz[i] - dz[i - 1]) ** 2
        for i in range(1, n)
    ]
    jerk_rms = math.sqrt(statistics.fmean(jerk_sq)) * sample_rate_hz
    dmags = [math.sqrt(v) for v in jerk_sq]
    noise_floor = max(1e-4, statistics.median(dmags) / 0.6745)
    low_amp_snr = min(20.0, dyn_rms / noise_floor)

    w_box = max(4, int(round(1.0 * sample_rate_hz)))
    ps_x, ps_y, ps_z = [0.0] * (n + 1), [0.0] * (n + 1), [0.0] * (n + 1)
    for i in range(n):
        ps_x[i + 1] = ps_x[i] + ax[i]
        ps_y[i + 1] = ps_y[i] + ay[i]
        ps_z[i + 1] = ps_z[i] + az[i]
    bx = [(ps_x[i + 1] - ps_x[max(0, i + 1 - w_box)]) / min(w_box, i + 1) for i in range(n)]
    by = [(ps_y[i + 1] - ps_y[max(0, i + 1 - w_box)]) / min(w_box, i + 1) for i in range(n)]
    bz = [(ps_z[i + 1] - ps_z[max(0, i + 1 - w_box)]) / min(w_box, i + 1) for i in range(n)]
    unit_b: list[tuple[float, float, float]] = []
    for i in range(n):
        bm = max(1e-6, math.sqrt(bx[i] ** 2 + by[i] ** 2 + bz[i] ** 2))
        unit_b.append((bx[i] / bm, by[i] / bm, bz[i] / bm))
    mbx = statistics.fmean(u[0] for u in unit_b)
    mby = statistics.fmean(u[1] for u in unit_b)
    mbz = statistics.fmean(u[2] for u in unit_b)
    tilt_std = math.sqrt(
        statistics.fmean((u[0] - mbx) ** 2 + (u[1] - mby) ** 2 + (u[2] - mbz) ** 2 for u in unit_b)
    )

    cxx = statistics.fmean(v * v for v in dx)
    cyy = statistics.fmean(v * v for v in dy)
    czz = statistics.fmean(v * v for v in dz)
    cxy = statistics.fmean(dx[i] * dy[i] for i in range(n))
    cxz = statistics.fmean(dx[i] * dz[i] for i in range(n))
    cyz = statistics.fmean(dy[i] * dz[i] for i in range(n))
    tr_a = max(1e-9, cxx + cyy + czz)
    ux, uy, uz = 1.0, 0.5, 0.25
    for _ in range(18):
        nx = cxx * ux + cxy * uy + cxz * uz
        ny = cxy * ux + cyy * uy + cyz * uz
        nz = cxz * ux + cyz * uy + czz * uz
        nm = math.sqrt(nx * nx + ny * ny + nz * nz)
        if nm <= 1e-12:
            break
        ux, uy, uz = nx / nm, ny / nm, nz / nm
    lam1 = max(
        0.0,
        ux * (cxx * ux + cxy * uy + cxz * uz)
        + uy * (cxy * ux + cyy * uy + cyz * uz)
        + uz * (cxz * ux + cyz * uy + czz * uz),
    )
    pca_lin = min(1.0, lam1 / tr_a)
    u1_grav = abs(ux * eg[0] + uy * eg[1] + uz * eg[2])

    par_sq = statistics.fmean((dx[i] * eg[0] + dy[i] * eg[1] + dz[i] * eg[2]) ** 2 for i in range(n))
    par_frac = par_sq / tr_a
    perp_frac = max(0.0, 1.0 - par_frac)
    par_perp_diff = par_frac - perp_frac

    amag_raw = [math.sqrt(ax[i] ** 2 + ay[i] ** 2 + az[i] ** 2) for i in range(n)]
    p_hi = _goertzel_band_power(amag_raw, sample_rate_hz, 3.0, min(8.0, 0.45 * sample_rate_hz))
    p_lo = _goertzel_band_power(amag_raw, sample_rate_hz, 0.2, 1.5)
    tremor_ratio = (p_hi / p_lo) if p_lo > 1e-9 else 0.0

    u1_sig = [dx[i] * ux + dy[i] * uy + dz[i] * uz for i in range(n)]
    step = max(1, int(round(sample_rate_hz / 10.0)))
    s10 = u1_sig[::step]
    best_acf = 0.0
    best_per = 0.0
    if len(s10) >= 30:
        m10 = statistics.fmean(s10)
        c10 = [v - m10 for v in s10]
        e10 = sum(v * v for v in c10)
        if e10 > 1e-9:
            max_lag = min(45, len(c10) // 2)
            for lag in range(7, max_lag + 1):
                r = sum(c10[i] * c10[i - lag] for i in range(lag, len(c10))) / e10
                if r > best_acf:
                    best_acf = r
                    best_per = lag / 10.0

    has_gyro = all(
        axis is not None and len(axis) >= n and all(math.isfinite(v) for v in axis[:n])
        for axis in (gx_dps, gy_dps, gz_dps)
    )
    gyro_rms = 0.0
    gyro_disp = 0.0
    if has_gyro:
        assert gx_dps is not None and gy_dps is not None and gz_dps is not None
        gmags = sorted(math.sqrt(gx_dps[i] ** 2 + gy_dps[i] ** 2 + gz_dps[i] ** 2) for i in range(n))
        gyro_rms = math.sqrt(statistics.fmean(v * v for v in gmags))
        p10 = gmags[int(0.10 * n)]
        p50 = gmags[n // 2]
        p90 = gmags[min(n - 1, int(0.90 * n))]
        gyro_disp = (p90 - p10) / max(1.0, p50)
    rot_lin = (gyro_rms / max(0.05, dyn_rms * 140.0)) if has_gyro else 0.0

    return StationaryHandFeatures(
        dyn_rms_g=dyn_rms,
        p95_dyn_g=p95_dyn,
        jerk_rms_g_per_s=jerk_rms,
        tilt_std=tilt_std,
        pca_linearity_1d=pca_lin,
        gyro_rms_dps=gyro_rms,
        gyro_dispersion_ratio=gyro_disp,
        micro_tremor_ratio=tremor_ratio,
        low_amp_acf_peak=max(0.0, best_acf),
        low_amp_period_s=best_per,
        low_amp_snr=low_amp_snr,
        par_perp_diff=par_perp_diff,
        u1_grav_align=u1_grav,
        rot_lin_ratio=rot_lin,
        hr_delta_bpm=hr_delta,
        has_gyro=has_gyro,
        has_usable_motion=True,
    )


def classify_stationary_vs_rest(features: StationaryHandFeatures) -> StationaryHandState:
    """Separate dynamic exercise, low-amplitude periodic reps, HR-supported isometric hold, and rest.

    Lab V8 validation on DSADS (64 rest windows) and MHEALTH (90 rest windows) showed raw white-noise
    3-8 Hz / 0.2-1.5 Hz tremor ratio stays elevated during dead-still rest (median 1.11-2.14), so
    isometric hold requires elevated HR delta (>=25 bpm) rather than tremor ratio alone.
    """
    if not features.has_usable_motion:
        return StationaryHandState.UNAVAILABLE
    if features.dyn_rms_g >= 0.06:
        return StationaryHandState.DYNAMIC_EXERCISE
    if features.dyn_rms_g >= 0.025 and features.low_amp_acf_peak >= 0.50 and features.low_amp_snr >= 2.2:
        return StationaryHandState.LOW_AMP_PERIODIC
    if features.tilt_std < 0.08 and features.hr_delta_bpm is not None and features.hr_delta_bpm >= 25.0:
        return StationaryHandState.ISOMETRIC_STATIC_HOLD
    return StationaryHandState.STATIONARY_REST


def count_low_amplitude_reps(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    sample_rate_hz: float = 50.0,
) -> int:
    """Count periodic low-amplitude reps strictly within [0.025g, 0.06g); returns 0 otherwise."""
    f = extract_stationary_hand_features(ax, ay, az, gx_dps, gy_dps, gz_dps, sample_rate_hz=sample_rate_hz)
    if not f.has_usable_motion or f.dyn_rms_g < 0.025 or f.dyn_rms_g >= 0.06 or f.low_amp_acf_peak < 0.50 or f.low_amp_snr < 2.2:
        return 0
    n = min(len(ax), len(ay), len(az))
    mx, my, mz = statistics.fmean(ax[:n]), statistics.fmean(ay[:n]), statistics.fmean(az[:n])
    dx = [ax[i] - mx for i in range(n)]
    dy = [ay[i] - my for i in range(n)]
    dz = [az[i] - mz for i in range(n)]
    vars_ = [statistics.fmean(v * v for v in arr) for arr in (dx, dy, dz)]
    sig = (dx, dy, dz)[vars_.index(max(vars_))]
    win = max(3, int(round(0.28 * sample_rate_hz)))
    ps = [0.0] * (n + 1)
    for i, v in enumerate(sig):
        ps[i + 1] = ps[i] + v
    sm = [(ps[i + 1] - ps[max(0, i + 1 - win)]) / min(win, i + 1) for i in range(n)]
    srt = sorted(sm)
    span = srt[min(n - 1, int(0.95 * n))] - srt[int(0.05 * n)]
    if span < 0.035:
        return 0
    min_gap = max(
        int(round(0.70 * sample_rate_hz)),
        int(round(0.60 * max(0.7, f.low_amp_period_s) * sample_rate_hz)),
    )
    prom = 0.35 * span
    peaks: list[int] = []
    cur_min = sm[0]
    cur_max = sm[0]
    looking_peak = True
    last_p = -min_gap
    for i in range(1, n):
        v = sm[i]
        if looking_peak:
            if v > cur_max:
                cur_max = v
            if v < cur_min:
                cur_min = v
            if (cur_max - cur_min) >= prom and (cur_max - v) >= 0.45 * prom and (i - last_p) >= min_gap:
                peaks.append(i)
                last_p = i
                looking_peak = False
                cur_min = v
        else:
            if v < cur_min:
                cur_min = v
            if v > cur_max:
                cur_max = v
            if (v - cur_min) >= 0.45 * prom:
                looking_peak = True
                cur_max = v
    if len(peaks) < 2:
        return 0
    ibis = [(peaks[k] - peaks[k - 1]) / sample_rate_hz for k in range(1, len(peaks))]
    if len(ibis) >= 2:
        mean_i = statistics.fmean(ibis)
        cv = math.sqrt(statistics.fmean((x - mean_i) ** 2 for x in ibis)) / max(1e-6, mean_i)
        if cv > 0.35:
            return 0
    return len(peaks)


def embed_biomech_hybrid_79d(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    sample_rate_hz: float = 50.0,
) -> list[float]:
    """79-D feature vector: hybrid 65-D canonical + 14-D V8 stationary/biomechanical descriptors."""
    f = extract_stationary_hand_features(ax, ay, az, gx_dps, gy_dps, gz_dps, sample_rate_hz=sample_rate_hz)
    if not f.has_usable_motion:
        return []
    # The legacy embedding must receive the same valid gyro availability.
    gyro = (gx_dps, gy_dps, gz_dps) if f.has_gyro else (None, None, None)
    return embed_hybrid_65d(
        ax, ay, az, *gyro, sample_rate_hz=sample_rate_hz
    ) + f.as_vector()


def score_biomech_hierarchical(
    feats: Sequence[float],
    mu: Sequence[float],
    sd: Sequence[float],
    fw: Sequence[float],
    wg: Sequence[float],
    centroids: dict[str, Sequence[Sequence[float]]],
    family_by_label: dict[str, str],
    *,
    fam_min_sim: float = 0.25,
    exact_min_margin: float = 0.015,
) -> tuple[str | None, str | None, float, float]:
    """Score Fisher-centered embeddings hierarchically: returns (family, exact_or_None, fam_sim, exact_sim)."""
    d = len(mu)
    if (
        not centroids or d == 0 or len(feats) < d
        or any(len(v) != d for v in (sd, fw, wg))
        or not all(math.isfinite(x) for v in (feats[:d], mu, sd, fw, wg) for x in v)
        or any(x < 0.0 for x in sd)
        or any(
            label not in family_by_label or not family_by_label[label] or not cts
            or any(len(c) != d or not all(math.isfinite(x) for x in c) for c in cts)
            for label, cts in centroids.items()
        )
    ):
        return None, None, 0.0, 0.0
    raw = [((feats[i] - mu[i]) / max(1e-6, sd[i])) * fw[i] - wg[i] for i in range(d)]
    norm = math.sqrt(sum(x * x for x in raw))
    if not math.isfinite(norm) or norm <= 1e-12:
        return None, None, 0.0, 0.0
    e = [x / norm for x in raw]
    ex_scores = sorted(
        ((cls, max(sum(a * b for a, b in zip(e, c)) for c in cts)) for cls, cts in centroids.items()),
        key=lambda item: (-item[1], item[0]),
    )
    if not all(math.isfinite(sc) for _, sc in ex_scores):
        return None, None, 0.0, 0.0
    fam_scores: dict[str, float] = {}
    for cls, sc in ex_scores:
        fm = family_by_label[cls]
        if fm not in fam_scores or sc > fam_scores[fm]:
            fam_scores[fm] = sc
    ranked = sorted(fam_scores.items(), key=lambda kv: (-kv[1], kv[0]))
    top_fam, fam_sim = ranked[0]
    # A cross-family tie contains no evidence for choosing either family.
    if top_fam == "unknown" or (len(ranked) > 1 and ranked[1][1] == fam_sim):
        return None, None, fam_sim, fam_sim
    in_fam = [(cls, sc) for cls, sc in ex_scores if family_by_label[cls] == top_fam]
    best_cls, best_sim = in_fam[0]
    margin = best_sim - (in_fam[1][1] if len(in_fam) > 1 else 0.0)
    fam_ok = fam_sim >= fam_min_sim
    exact_ok = fam_ok and margin >= exact_min_margin
    return (top_fam if fam_ok else None), (best_cls if exact_ok else None), fam_sim, best_sim


# ---------------------------------------------------------------------------
# Lab V9 — PCA-Subspace + Diagonal-Mahalanobis OOD Rejection (Shadow Mode)
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class SubspaceOODClassStats:
    mu: tuple[float, ...]
    sd: tuple[float, ...]


@dataclass(frozen=True)
class SubspaceOODModel:
    fisher_mu: tuple[float, ...]
    fisher_sd: tuple[float, ...]
    fisher_fw: tuple[float, ...]
    fisher_wg: tuple[float, ...]
    fisher_centroids: dict[str, tuple[tuple[float, ...], ...]]
    diag_g_mu: tuple[float, ...]
    diag_g_sd: tuple[float, ...]
    diag_cls_stats: dict[str, SubspaceOODClassStats]
    pca_mu: tuple[float, ...]
    pca_sd: tuple[float, ...]
    pca_proj: tuple[tuple[float, ...], ...]
    pca_evals: tuple[float, ...]
    pca_tail_var: float
    gate_weights: tuple[float, ...]
    gate_bias: float
    gate_threshold: float
    family_by_label: dict[str, str]

    @classmethod
    def from_dict(cls, raw: dict) -> SubspaceOODModel:
        return cls(
            fisher_mu=tuple(float(x) for x in raw["fisher_mu"]),
            fisher_sd=tuple(float(x) for x in raw["fisher_sd"]),
            fisher_fw=tuple(float(x) for x in raw["fisher_fw"]),
            fisher_wg=tuple(float(x) for x in raw["fisher_wg"]),
            fisher_centroids={
                str(k): tuple(tuple(float(v) for v in vec) for vec in vecs)
                for k, vecs in raw["fisher_centroids"].items()
            },
            diag_g_mu=tuple(float(x) for x in raw["diag_g_mu"]),
            diag_g_sd=tuple(float(x) for x in raw["diag_g_sd"]),
            diag_cls_stats={
                str(k): SubspaceOODClassStats(
                    mu=tuple(float(v) for v in st["mu"]),
                    sd=tuple(float(v) for v in st["sd"]),
                )
                for k, st in raw["diag_cls_stats"].items()
            },
            pca_mu=tuple(float(x) for x in raw["pca_mu"]),
            pca_sd=tuple(float(x) for x in raw["pca_sd"]),
            pca_proj=tuple(tuple(float(v) for v in row) for row in raw["pca_proj"]),
            pca_evals=tuple(float(x) for x in raw["pca_evals"]),
            pca_tail_var=float(raw["pca_tail_var"]),
            gate_weights=tuple(float(x) for x in raw["gate_weights"]),
            gate_bias=float(raw["gate_bias"]),
            gate_threshold=float(raw.get("gate_threshold", 0.60)),
            family_by_label={str(k): str(v) for k, v in raw.get("family_by_label", {}).items()},
        )


@dataclass(frozen=True)
class SubspaceOODDecision:
    accepted: bool
    ood_prob: float
    top_exercise: str | None
    top_family: str | None
    hierarchical_exercise: str | None
    cos_sim: float
    margin: float
    diag_mahal: float
    difs: float
    dffs: float
    rejected_reason: str | None = None


_DEFAULT_V9_SUBSPACE_OOD_MODEL: SubspaceOODModel | None = None


def load_default_v9_subspace_ood_model() -> SubspaceOODModel:
    """Lazily load STRAP V9 79-D PCA-subspace OOD gate trained strictly on MM-Fit TRAIN={0,1,5,6}."""
    global _DEFAULT_V9_SUBSPACE_OOD_MODEL
    if _DEFAULT_V9_SUBSPACE_OOD_MODEL is not None:
        return _DEFAULT_V9_SUBSPACE_OOD_MODEL
    bundle_path = Path(__file__).with_name("v9_subspace_ood_bundle.json")
    raw = json.loads(bundle_path.read_text(encoding="utf-8"))
    _DEFAULT_V9_SUBSPACE_OOD_MODEL = SubspaceOODModel.from_dict(raw)
    return _DEFAULT_V9_SUBSPACE_OOD_MODEL


def score_pca_subspace_ood(feats: Sequence[float], model: SubspaceOODModel) -> tuple[float, float, float]:
    """Compute low-rank subspace Mahalanobis DIFS, orthogonal residual DFFS, and combined norm."""
    d = len(model.pca_mu)
    if d == 0 or len(feats) < d:
        return 0.0, 0.0, 0.0
    z = [(feats[i] - model.pca_mu[i]) / max(1e-6, model.pca_sd[i]) for i in range(d)]
    k_modes = len(model.pca_proj)
    proj = [sum(model.pca_proj[m][i] * z[i] for i in range(d)) for m in range(k_modes)]
    difs = math.sqrt(sum((proj[m] * proj[m]) / max(1e-6, model.pca_evals[m]) for m in range(k_modes)) / d)
    z_rec = [sum(model.pca_proj[m][i] * proj[m] for m in range(k_modes)) for i in range(d)]
    res_sq = sum((z[i] - z_rec[i]) ** 2 for i in range(d))
    dffs = math.sqrt((res_sq / max(1e-6, model.pca_tail_var)) / d)
    return difs, dffs, math.hypot(difs, dffs)


def _valid_v9_ood_model(m: SubspaceOODModel) -> bool:
    """Check the complete fixed 79-D gate contract before any indexing or evidence use."""
    d = 79

    def vector(v: Sequence[float], count: int = d) -> bool:
        return len(v) == count and all(math.isfinite(x) for x in v)

    return (
        all(vector(v) for v in (m.fisher_mu, m.fisher_sd, m.fisher_fw, m.fisher_wg,
                                m.diag_g_mu, m.diag_g_sd, m.pca_mu, m.pca_sd))
        and all(x >= 0.0 for v in (m.fisher_sd, m.diag_g_sd, m.pca_sd) for x in v)
        and bool(m.fisher_centroids)
        and all(
            bool(label) and bool(m.family_by_label.get(label)) and m.family_by_label[label] != "unknown"
            and bool(cts) and all(vector(c) for c in cts)
            and (st := m.diag_cls_stats.get(label)) is not None
            and vector(st.mu) and vector(st.sd) and all(x >= 0.0 for x in st.sd)
            for label, cts in m.fisher_centroids.items()
        )
        and 0 < len(m.pca_proj) <= d and all(vector(row) for row in m.pca_proj)
        and vector(m.pca_evals, len(m.pca_proj)) and all(x > 0.0 for x in m.pca_evals)
        and math.isfinite(m.pca_tail_var) and m.pca_tail_var > 0.0
        and vector(m.gate_weights, 11) and math.isfinite(m.gate_bias)
        and math.isfinite(m.gate_threshold) and 0.0 <= m.gate_threshold <= 1.0
    )


def score_subspace_ood_gate(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    model: SubspaceOODModel | None = None,
    sample_rate_hz: float = 50.0,
    fam_min_sim: float = 0.25,
    exact_min_margin: float = 0.015,
) -> SubspaceOODDecision:
    """Evaluate 79-D Fisher + PCA-20 subspace OOD rejection gate without touching production gating."""
    n = min(len(ax), len(ay), len(az))
    if n < 20 or not math.isfinite(sample_rate_hz) or sample_rate_hz <= 0.0:
        return SubspaceOODDecision(False, 0.0, None, None, None, 0.0, 0.0, 0.0, 0.0, 0.0, "insufficient_samples")
    sf = extract_stationary_hand_features(ax, ay, az, gx_dps, gy_dps, gz_dps, sample_rate_hz=sample_rate_hz)
    if not sf.has_usable_motion:
        return SubspaceOODDecision(False, 0.0, None, None, None, 0.0, 0.0, 0.0, 0.0, 0.0, "unavailable_motion")
    if sf.dyn_rms_g < 0.06:
        return SubspaceOODDecision(False, 0.0, None, None, None, 0.0, 0.0, 0.0, 0.0, 0.0, "low_motion")

    try:
        m = model if model is not None else load_default_v9_subspace_ood_model()
    except (OSError, ValueError, TypeError, KeyError, OverflowError):
        return SubspaceOODDecision(False, 0.0, None, None, None, 0.0, 0.0, 0.0, 0.0, 0.0, "invalid_model")
    if not _valid_v9_ood_model(m):
        return SubspaceOODDecision(False, 0.0, None, None, None, 0.0, 0.0, 0.0, 0.0, 0.0, "invalid_model")
    f79 = embed_biomech_hybrid_79d(ax, ay, az, gx_dps, gy_dps, gz_dps, sample_rate_hz=sample_rate_hz)
    d = len(m.fisher_mu)
    if len(f79) != d or not all(math.isfinite(x) for x in f79):
        return SubspaceOODDecision(False, 0.0, None, None, None, 0.0, 0.0, 0.0, 0.0, 0.0, "invalid_model")

    e = _l2_normalize([((f79[i] - m.fisher_mu[i]) / max(1e-6, m.fisher_sd[i])) * m.fisher_fw[i] - m.fisher_wg[i] for i in range(d)])
    ex_scores = sorted(
        ((cls, max(sum(a * b for a, b in zip(e, c)) for c in cts)) for cls, cts in m.fisher_centroids.items()),
        key=lambda item: (-item[1], item[0]),
    )
    top_ex, cos1 = ex_scores[0]
    margin = cos1 - (ex_scores[1][1] if len(ex_scores) > 1 else 0.0)

    cls_st = m.diag_cls_stats[top_ex]
    dd = math.sqrt(
        statistics.fmean(
            ((((f79[i] - m.diag_g_mu[i]) / max(1e-6, m.diag_g_sd[i])) - cls_st.mu[i]) / max(1e-6, cls_st.sd[i])) ** 2
            for i in range(d)
        )
    )

    difs, dffs, dm_approx = score_pca_subspace_ood(f79, m)
    gate_vec = (cos1, margin, dd, difs, dffs, dm_approx, sf.dyn_rms_g, f79[30], f79[33], f79[36], sf.pca_linearity_1d)
    logit = sum(w * x for w, x in zip(m.gate_weights, gate_vec)) + m.gate_bias
    if not math.isfinite(logit) or not all(math.isfinite(x) for x in gate_vec):
        return SubspaceOODDecision(False, 0.0, None, None, None, 0.0, 0.0, 0.0, 0.0, 0.0, "invalid_model")
    ood_prob = 1.0 / (1.0 + math.exp(-max(-30.0, min(30.0, logit))))
    accepted = ood_prob >= m.gate_threshold

    fam_scores: dict[str, float] = {}
    for cls, sc in ex_scores:
        fm = m.family_by_label[cls]
        if fm not in fam_scores or sc > fam_scores[fm]:
            fam_scores[fm] = sc
    ranked = sorted(fam_scores.items(), key=lambda kv: (-kv[1], kv[0]))
    top_fam_s, fam_sim = ranked[0]
    in_fam = [(cls, sc) for cls, sc in ex_scores if m.family_by_label[cls] == top_fam_s]
    tied_families = len(ranked) > 1 and ranked[1][1] == fam_sim
    fam_out = top_fam_s if (accepted and not tied_families and fam_sim >= fam_min_sim) else None
    in_fam_margin = in_fam[0][1] - (in_fam[1][1] if len(in_fam) > 1 else 0.0)
    hier_ex = in_fam[0][0] if (fam_out is not None and in_fam_margin >= exact_min_margin) else None
    return SubspaceOODDecision(
        accepted=accepted,
        ood_prob=ood_prob,
        top_exercise=(top_ex if accepted and (len(ex_scores) == 1 or margin > 0.0) else None),
        top_family=fam_out,
        hierarchical_exercise=hier_ex,
        cos_sim=cos1,
        margin=margin,
        diag_mahal=dd,
        difs=difs,
        dffs=dffs,
        rejected_reason=(None if accepted else "subspace_ood"),
    )
