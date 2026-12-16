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

    # Project onto local 2s dominant dynamic axis so exercise transitions (e.g. Z->X supersets) retain peaks
    chunk = max(int(round(2.0 * sample_rate_hz)), 10)
    raw_lin: list[float] = []
    for base in range(0, n, chunk):
        end = min(n, base + chunk)
        sv = [
            statistics.fmean(v * v for v in dx[base:end]),
            statistics.fmean(v * v for v in dy[base:end]),
            statistics.fmean(v * v for v in dz[base:end]),
        ]
        k = sv.index(max(sv))
        raw_lin.extend((dx, dy, dz)[k][base:end])

    stds = [math.sqrt(statistics.fmean(v * v for v in arr)) for arr in (dx, dy, dz)]
    use_rotational = False
    if gx_dps and gy_dps and gz_dps:
        m = min(n, len(gx_dps), len(gy_dps), len(gz_dps))
        if m > 0:
            gstds = [math.sqrt(statistics.fmean(v * v for v in arr[:m])) for arr in (gx_dps, gy_dps, gz_dps)]
            if max(gstds) > 45.0 and (max(gstds) / 140.0) > max(stds) * 1.15:
                use_rotational = True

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
    smooth = [statistics.fmean(raw_sig[max(0, i - win + 1) : i + 1]) for i in range(n)]

    # Estimate fundamental rep period at 10 Hz with strict (>1.05x) octave guard to prevent double counting
    step10 = max(1, int(round(sample_rate_hz / 10.0)))
    s10 = [smooth[i] for i in range(0, n, step10)]
    min_gap_s = min_period_s
    if len(s10) >= 60 and not use_rotational:
        m10 = statistics.fmean(s10)
        c10 = [v - m10 for v in s10]
        e10 = sum(v * v for v in c10)
        if e10 > 1e-9:
            acf = {
                lag: sum(c10[i] * c10[i - lag] for i in range(lag, len(c10))) / e10
                for lag in range(10, min(46, len(c10) // 2))
            }
            if acf:
                best_lag = max(acf, key=lambda k: acf[k])
                dbl = best_lag * 2
                for cand_d in (dbl - 1, dbl, dbl + 1):
                    if cand_d in acf and acf[cand_d] > 1.05 * max(0.0, acf[best_lag]) and acf[cand_d] >= 0.25:
                        best_lag = cand_d
                        break
                if acf[best_lag] >= 0.25:
                    min_gap_s = max(min_period_s, 0.68 * (best_lag / 10.0))

    srt = sorted(smooth)
    dyn_range = srt[min(n - 1, int(0.90 * n))] - srt[int(0.10 * n)]
    eff_prom = max(min_prominence, 0.28 * dyn_range) if dyn_range >= 0.05 else min_prominence
    min_gap_samples = max(2, int(round(min_gap_s * sample_rate_hz)))

    raw_cands: list[tuple[float, float]] = []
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
            if rom >= eff_prom and cur_max - v >= eff_prom * 0.40:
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
            if v - cur_min >= eff_prom * 0.40:
                looking_for_peak = True
                cur_max = v
    if looking_for_peak and (cur_max - cur_min) >= eff_prom and (len(smooth) - 1 - last_rep_i) >= min_gap_samples:
        raw_cands.append((round((len(smooth) - 1) / sample_rate_hz, 3), cur_max - cur_min))

    if len(raw_cands) <= 2:
        return [t for t, _ in raw_cands], 0

    roms_sorted = sorted(r for _, r in raw_cands)
    upper_half = roms_sorted[len(roms_sorted) // 2 :]
    ref_rom = statistics.median(upper_half) if upper_half else roms_sorted[-1]
    rom_floor = max(eff_prom * 0.85, 0.42 * ref_rom)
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
