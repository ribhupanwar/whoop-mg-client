"""STRAP TITAN Activity Intelligence — Next-Generation Local Wearable Engine (Shadow / Research).

Independent multi-domain feature extraction, multi-prototype Fisher-posture classification,
open-set unknown rejection, reversible local personalization, unknown activity clustering,
and gap-aware 9-state multisport lifecycle tracking. Zero external dependencies (stdlib only),
designed for bit-exact behavioral parity with `ios/Strap/Analysis/TitanActivityIntelligence.swift`.

Protected physiological algorithms (Sleep, Recovery, Strain, HRV, RHR, Respiration, SkinTemp,
Calories) and BLE ACK semantics are untouched. Shadow/research only until independently promoted.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from enum import Enum
import hashlib
import json
import math
from pathlib import Path
import statistics
from typing import Sequence


class OrientationMode(str, Enum):
    """Explicit sensor orientation assumption for wrist-worn IMU classification."""

    WRIST_STANDARD = "wrist_standard"
    MOUNT_INVARIANT = "mount_invariant"


class TitanActivityFamily(str, Enum):
    """Level-1 hierarchical movement taxonomy."""

    REST = "rest"
    DAILY_MOVEMENT = "daily_movement"
    LOCOMOTION = "locomotion"
    CYCLIC_CARDIO = "cyclic_cardio"
    STRENGTH_TRAINING = "strength_training"
    UNKNOWN = "unknown"


class TitanSportSublabel(str, Enum):
    """Level-2 STRAP-canonical sport/activity taxonomy (shadow-gated unless validated)."""

    STATIONARY_REST = "stationary_rest"
    DAILY_CHORES = "daily_chores"
    WALKING = "walking"
    RUNNING = "running"
    TREADMILL_RUNNING = "treadmill_running"
    CYCLING = "cycling"
    INDOOR_CYCLING = "indoor_cycling"
    OUTDOOR_CYCLING = "outdoor_cycling"
    ELLIPTICAL = "elliptical"
    ROWING = "rowing"
    STAIR_CLIMBING = "stair_climbing"
    STRENGTH_TRAINING = "strength_training"
    OTHER_ACTIVITY = "other_activity"
    UNKNOWN = "unknown"


SPORT_TO_FAMILY: dict[TitanSportSublabel, TitanActivityFamily] = {
    TitanSportSublabel.STATIONARY_REST: TitanActivityFamily.REST,
    TitanSportSublabel.DAILY_CHORES: TitanActivityFamily.DAILY_MOVEMENT,
    TitanSportSublabel.WALKING: TitanActivityFamily.LOCOMOTION,
    TitanSportSublabel.RUNNING: TitanActivityFamily.LOCOMOTION,
    TitanSportSublabel.TREADMILL_RUNNING: TitanActivityFamily.LOCOMOTION,
    TitanSportSublabel.STAIR_CLIMBING: TitanActivityFamily.LOCOMOTION,
    TitanSportSublabel.CYCLING: TitanActivityFamily.CYCLIC_CARDIO,
    TitanSportSublabel.INDOOR_CYCLING: TitanActivityFamily.CYCLIC_CARDIO,
    TitanSportSublabel.OUTDOOR_CYCLING: TitanActivityFamily.CYCLIC_CARDIO,
    TitanSportSublabel.ELLIPTICAL: TitanActivityFamily.CYCLIC_CARDIO,
    TitanSportSublabel.ROWING: TitanActivityFamily.CYCLIC_CARDIO,
    TitanSportSublabel.STRENGTH_TRAINING: TitanActivityFamily.STRENGTH_TRAINING,
    TitanSportSublabel.OTHER_ACTIVITY: TitanActivityFamily.DAILY_MOVEMENT,
    TitanSportSublabel.UNKNOWN: TitanActivityFamily.UNKNOWN,
}

# Mapping from authorized historical activity export names into canonical STRAP sublabels (display/mapping only).
EXPORT_ACTIVITY_TAXONOMY: dict[str, TitanSportSublabel] = {
    "walking": TitanSportSublabel.WALKING,
    "running": TitanSportSublabel.RUNNING,
    "treadmill running": TitanSportSublabel.TREADMILL_RUNNING,
    "cycling": TitanSportSublabel.CYCLING,
    "spin": TitanSportSublabel.INDOOR_CYCLING,
    "indoor cycling": TitanSportSublabel.INDOOR_CYCLING,
    "mountain biking": TitanSportSublabel.OUTDOOR_CYCLING,
    "elliptical": TitanSportSublabel.ELLIPTICAL,
    "rowing": TitanSportSublabel.ROWING,
    "stairmaster": TitanSportSublabel.STAIR_CLIMBING,
    "weightlifting": TitanSportSublabel.STRENGTH_TRAINING,
    "strength trainer": TitanSportSublabel.STRENGTH_TRAINING,
    "functional fitness": TitanSportSublabel.STRENGTH_TRAINING,
    "other": TitanSportSublabel.OTHER_ACTIVITY,
}


def _l2_normalize(vec: Sequence[float]) -> list[float]:
    n = math.sqrt(sum(v * v for v in vec))
    return [v / n for v in vec] if n > 1e-12 else [0.0] * len(vec)


def _goertzel_band_powers(
    signal: Sequence[float],
    sample_rate_hz: float,
    bands: Sequence[tuple[float, float]],
    *,
    downsample_above: int = 200,
) -> list[float]:
    n = len(signal)
    if n < 8 or sample_rate_hz <= 0.0:
        return [0.0] * len(bands)
    mean_v = statistics.fmean(signal)
    centered = [v - mean_v for v in signal]
    step = 2 if n > downsample_above else 1
    out: list[float] = []
    for f_lo, f_hi in bands:
        p_band = 0.0
        for f in (f_lo, 0.5 * (f_lo + f_hi), f_hi):
            w = step * (2.0 * math.pi * f / sample_rate_hz)
            cs, sn = math.cos(w), math.sin(w)
            cr, sr, re_v, im_v = 1.0, 0.0, 0.0, 0.0
            for i in range(0, n, step):
                v = centered[i]
                re_v += v * cr
                im_v += v * sr
                cr, sr = cr * cs - sr * sn, cr * sn + sr * cs
            p_band += re_v * re_v + im_v * im_v
        out.append(p_band)
    return out


def _dominant_pca_axis(
    dx: Sequence[float], dy: Sequence[float], dz: Sequence[float], iterations: int = 18
) -> tuple[tuple[float, float, float], float]:
    n = len(dx)
    if n == 0:
        return (1.0, 0.0, 0.0), 0.0
    cxx = statistics.fmean(v * v for v in dx)
    cyy = statistics.fmean(v * v for v in dy)
    czz = statistics.fmean(v * v for v in dz)
    cxy = statistics.fmean(dx[i] * dy[i] for i in range(n))
    cxz = statistics.fmean(dx[i] * dz[i] for i in range(n))
    cyz = statistics.fmean(dy[i] * dz[i] for i in range(n))
    ux, uy, uz = 1.0, 0.5, 0.25
    for _ in range(iterations):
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
    return (ux, uy, uz), lam1


@dataclass(frozen=True)
class TitanFeatureVector:
    """Extracted feature vector plus unit gravity posture direction for explicit subspace comparison."""

    features: list[float]
    posture_eg: tuple[float, float, float]
    has_gyro: bool
    orientation_mode: OrientationMode


def extract_titan_gym_features(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    sample_rate_hz: float = 50.0,
    orientation_mode: OrientationMode = OrientationMode.WRIST_STANDARD,
) -> TitanFeatureVector:
    """Extract TITAN 37-D (6-axis) or 29-D (accel-only, zero-padding free) strength features.

    Trims 10% leading/trailing unrack transients when n >= 120, separates static gravity frame
    and dynamic motion, quantifies slow gravity tilt dispersion, concentric/eccentric asymmetry,
    Goertzel spectral power, multi-lag autocorrelation, and gyro-to-linear leverage.
    """
    n = min(len(ax), len(ay), len(az))
    has_g = (
        gx_dps is not None
        and gy_dps is not None
        and gz_dps is not None
        and min(len(gx_dps), len(gy_dps), len(gz_dps)) >= n
    )
    if n < 12 or sample_rate_hz <= 0.0:
        return TitanFeatureVector(
            features=[0.0] * (37 if has_g else 29),
            posture_eg=(0.0, 0.0, 1.0),
            has_gyro=has_g,
            orientation_mode=orientation_mode,
        )

    trim = int(0.10 * n) if n >= 120 else 0
    s0, s1 = trim, n - trim
    m = max(1, s1 - s0)
    axc, ayc, azc = ax[s0:s1], ay[s0:s1], az[s0:s1]
    mx, my, mz = statistics.fmean(axc), statistics.fmean(ayc), statistics.fmean(azc)
    gm = max(1e-6, math.sqrt(mx * mx + my * my + mz * mz))
    eg = (mx / gm, my / gm, mz / gm)

    dx = [axc[i] - mx for i in range(m)]
    dy = [ayc[i] - my for i in range(m)]
    dz = [azc[i] - mz for i in range(m)]
    vx_r = math.sqrt(statistics.fmean(v * v for v in dx))
    vy_r = math.sqrt(statistics.fmean(v * v for v in dy))
    vz_r = math.sqrt(statistics.fmean(v * v for v in dz))
    tot_a = max(1e-6, math.sqrt(vx_r * vx_r + vy_r * vy_r + vz_r * vz_r))

    a_par = [dx[i] * eg[0] + dy[i] * eg[1] + dz[i] * eg[2] for i in range(m)]
    amag = [math.sqrt(dx[i] * dx[i] + dy[i] * dy[i] + dz[i] * dz[i]) for i in range(m)]
    par_rms = math.sqrt(statistics.fmean(v * v for v in a_par))
    h_rms = math.sqrt(max(0.0, tot_a * tot_a - par_rms * par_rms))

    u1, lam1 = _dominant_pca_axis(dx, dy, dz)
    u1_grav = abs(u1[0] * eg[0] + u1[1] * eg[1] + u1[2] * eg[2])

    signed = orientation_mode == OrientationMode.WRIST_STANDARD
    posture = [eg[0], eg[1], eg[2]] if signed else sorted((abs(eg[0]), abs(eg[1]), abs(eg[2])), reverse=True)
    ax_fr = (
        [vx_r / tot_a, vy_r / tot_a, vz_r / tot_a]
        if signed
        else sorted((vx_r / tot_a, vy_r / tot_a, vz_r / tot_a), reverse=True)
    )

    wb = max(4, int(round(0.8 * sample_rate_hz)))
    psx, psy, psz = [0.0] * (m + 1), [0.0] * (m + 1), [0.0] * (m + 1)
    for i in range(m):
        psx[i + 1] = psx[i] + axc[i]
        psy[i + 1] = psy[i] + ayc[i]
        psz[i + 1] = psz[i] + azc[i]
    bx = [(psx[i + 1] - psx[max(0, i + 1 - wb)]) / min(wb, i + 1) for i in range(m)]
    by = [(psy[i + 1] - psy[max(0, i + 1 - wb)]) / min(wb, i + 1) for i in range(m)]
    bz = [(psz[i + 1] - psz[max(0, i + 1 - wb)]) / min(wb, i + 1) for i in range(m)]
    tilt_std = math.sqrt(statistics.pvariance(bx) + statistics.pvariance(by) + statistics.pvariance(bz))
    dots = sorted(
        max(
            -1.0,
            min(
                1.0,
                (bx[i] * eg[0] + by[i] * eg[1] + bz[i] * eg[2])
                / max(1e-6, math.sqrt(bx[i] * bx[i] + by[i] * by[i] + bz[i] * bz[i])),
            ),
        )
        for i in range(m)
    )
    tilt_deg = (math.acos(dots[max(0, int(0.05 * m))]) - math.acos(dots[min(m - 1, int(0.95 * m))])) / math.pi

    aps = sorted(a_par)
    ap95, ap05 = aps[min(m - 1, int(0.95 * m))], aps[int(0.05 * m)]
    ap_asym = (ap95 - abs(ap05)) / max(1e-4, ap95 + abs(ap05))
    ap_kurt = min(8.0, statistics.fmean(v**4 for v in a_par) / max(1e-8, par_rms**4) - 3.0)
    quiet = sum(1 for v in amag if v < 0.05) / m
    dj = max(1, int(round(0.08 * sample_rate_hz)))
    jerk = (
        math.sqrt(statistics.fmean((a_par[i] - a_par[i - dj]) ** 2 for i in range(dj, m))) / tot_a
        if m > dj
        else 0.0
    )

    rho = math.exp(-1.0 / (0.65 * sample_rate_hz))
    scv = (1.0 / sample_rate_hz) * 6.0
    vp = 0.0
    vps: list[float] = []
    for a in a_par:
        vp = rho * vp + a * scv
        vps.append(vp)
    vpss = sorted(vps)
    vp_rms = math.sqrt(statistics.fmean(v * v for v in vps))
    vp_asym = (vpss[min(m - 1, int(0.9 * m))] - vpss[m // 2]) / max(
        1e-6, vpss[min(m - 1, int(0.9 * m))] - vpss[int(0.1 * m)]
    )

    bands = ((0.18, 0.38), (0.38, 0.72), (0.72, 1.35), (1.35, 2.50))
    ps = _goertzel_band_powers(a_par, sample_rate_hz, bands)
    pt = max(1e-9, sum(ps))
    ms = statistics.fmean(a_par)
    c = [v - ms for v in a_par]
    es = sum(v * v for v in c)
    acfs: list[float] = []
    for sec in (0.4, 0.8, 1.4, 2.2):
        lag = int(round(sec * sample_rate_hz))
        acfs.append(sum(c[i] * c[i - lag] for i in range(lag, m)) / es if m > lag > 0 and es > 1e-9 else 0.0)

    core = [
        gm,
        *posture,
        *ax_fr,
        par_rms / tot_a,
        h_rms / tot_a,
        lam1 / (tot_a * tot_a),
        u1_grav,
        math.log1p(tot_a),
        math.log1p(par_rms),
        tilt_std,
        tilt_deg,
        ap_asym,
        ap_kurt,
        quiet,
        jerk,
        min(3.0, vp_rms),
        vp_asym,
        *(p / pt for p in ps),
        *acfs,
    ]
    eg_out = eg if signed else tuple(sorted((abs(eg[0]), abs(eg[1]), abs(eg[2])), reverse=True))
    if not has_g:
        return TitanFeatureVector(features=core, posture_eg=eg_out, has_gyro=False, orientation_mode=orientation_mode)

    assert gx_dps is not None and gy_dps is not None and gz_dps is not None
    gxc, gyc, gzc = gx_dps[s0:s1], gy_dps[s0:s1], gz_dps[s0:s1]
    vg, _ = _dominant_pca_axis(gxc, gyc, gzc)
    grx = math.sqrt(statistics.fmean(v * v for v in gxc))
    gry = math.sqrt(statistics.fmean(v * v for v in gyc))
    grz = math.sqrt(statistics.fmean(v * v for v in gzc))
    g_rms = max(1e-2, math.sqrt(grx * grx + gry * gry + grz * grz))
    g_par = [gxc[i] * eg[0] + gyc[i] * eg[1] + gzc[i] * eg[2] for i in range(m)]
    gp_rms = math.sqrt(statistics.fmean(v * v for v in g_par))
    g_ax = (
        [grx / g_rms, gry / g_rms, grz / g_rms]
        if signed
        else sorted((grx / g_rms, gry / g_rms, grz / g_rms), reverse=True)
    )
    feats = core + [
        math.log1p(g_rms / 10.0),
        min(10.0, g_rms / (100.0 * max(0.03, tot_a))),
        gp_rms / g_rms,
        abs(vg[0] * eg[0] + vg[1] * eg[1] + vg[2] * eg[2]),
        abs(vg[0] * u1[0] + vg[1] * u1[1] + vg[2] * u1[2]),
        *g_ax,
    ]
    return TitanFeatureVector(features=feats, posture_eg=eg_out, has_gyro=True, orientation_mode=orientation_mode)


def extract_titan_cardio_features(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    sample_rate_hz: float = 10.0,
) -> TitanFeatureVector:
    """Coordinate-free 43-D (6-axis) or 28-D (accel-only) continuous cardio/daily feature vector."""
    n = min(len(ax), len(ay), len(az))
    has_g = (
        gx_dps is not None
        and gy_dps is not None
        and gz_dps is not None
        and min(len(gx_dps), len(gy_dps), len(gz_dps)) >= n
    )
    if n < 10 or sample_rate_hz <= 0.0:
        return TitanFeatureVector(
            features=[0.0] * (43 if has_g else 28),
            posture_eg=(1.0, 0.0, 0.0),
            has_gyro=has_g,
            orientation_mode=OrientationMode.MOUNT_INVARIANT,
        )

    mx, my, mz = statistics.fmean(ax[:n]), statistics.fmean(ay[:n]), statistics.fmean(az[:n])
    gm = max(1e-6, math.sqrt(mx * mx + my * my + mz * mz))
    eg = (mx / gm, my / gm, mz / gm)
    eg_s = sorted((abs(eg[0]), abs(eg[1]), abs(eg[2])), reverse=True)

    dx = [ax[i] - mx for i in range(n)]
    dy = [ay[i] - my for i in range(n)]
    dz = [az[i] - mz for i in range(n)]
    a_par = [dx[i] * eg[0] + dy[i] * eg[1] + dz[i] * eg[2] for i in range(n)]
    amag = [math.sqrt(dx[i] * dx[i] + dy[i] * dy[i] + dz[i] * dz[i]) for i in range(n)]
    araw = [math.sqrt(ax[i] * ax[i] + ay[i] * ay[i] + az[i] * az[i]) for i in range(n)]
    par_rms = math.sqrt(statistics.fmean(v * v for v in a_par))
    tot_rms = math.sqrt(statistics.fmean(dx[i] * dx[i] + dy[i] * dy[i] + dz[i] * dz[i] for i in range(n)))
    h_rms = math.sqrt(max(0.0, tot_rms * tot_rms - par_rms * par_rms))
    jerk_a = math.sqrt(statistics.fmean((amag[i] - amag[i - 1]) ** 2 for i in range(1, n))) if n > 1 else 0.0
    araw_rms = math.sqrt(statistics.fmean(v * v for v in araw))
    crest_a = max(araw) / max(1e-6, araw_rms)

    bands = ((0.15, 0.45), (0.45, 1.10), (1.10, 2.10), (2.10, 4.20))
    ps_a = _goertzel_band_powers(a_par, sample_rate_hz, bands, downsample_above=1200)
    ps_m = _goertzel_band_powers(amag, sample_rate_hz, bands, downsample_above=1200)
    pta = max(1e-9, sum(ps_a))
    ptm = max(1e-9, sum(ps_m))

    lags_s = (0.3, 0.5, 0.8, 1.2, 2.0)

    def _acf(sig: Sequence[float]) -> list[float]:
        ms = statistics.fmean(sig)
        c = [v - ms for v in sig]
        e = sum(v * v for v in c)
        out: list[float] = []
        for s in lags_s:
            lag = int(round(s * sample_rate_hz))
            out.append(sum(c[i] * c[i - lag] for i in range(lag, n)) / e if n > lag > 0 and e > 1e-9 else 0.0)
        return out

    base_a = [
        eg_s[0],
        eg_s[1],
        eg_s[2],
        math.log1p(gm),
        math.log1p(statistics.fmean(araw)),
        math.log1p(tot_rms),
        math.log1p(par_rms),
        math.log1p(h_rms),
        par_rms / max(1e-4, tot_rms),
        math.log1p(jerk_a),
        crest_a,
    ]
    if not has_g:
        feats = base_a + [p / pta for p in ps_a] + [p / ptm for p in ps_m] + _acf(a_par) + _acf(amag)
        return TitanFeatureVector(
            features=feats[:28],
            posture_eg=(eg_s[0], eg_s[1], eg_s[2]),
            has_gyro=False,
            orientation_mode=OrientationMode.MOUNT_INVARIANT,
        )

    assert gx_dps is not None and gy_dps is not None and gz_dps is not None
    gx, gy, gz = gx_dps[:n], gy_dps[:n], gz_dps[:n]
    gmag = [math.sqrt(gx[i] ** 2 + gy[i] ** 2 + gz[i] ** 2) for i in range(n)]
    g_par = [gx[i] * eg[0] + gy[i] * eg[1] + gz[i] * eg[2] for i in range(n)]
    g_rms = math.sqrt(statistics.fmean(v * v for v in gmag))
    gp_rms = math.sqrt(statistics.fmean(v * v for v in g_par))
    jerk_g = math.sqrt(statistics.fmean((gmag[i] - gmag[i - 1]) ** 2 for i in range(1, n))) if n > 1 else 0.0
    crest_g = max(gmag) / max(1e-6, g_rms) if g_rms > 1e-6 else 1.0
    ps_g = _goertzel_band_powers(gmag, sample_rate_hz, bands, downsample_above=1200)
    ptg = max(1e-9, sum(ps_g))
    feats = (
        base_a
        + [
            math.log1p(g_rms),
            math.log1p(gp_rms),
            gp_rms / max(1e-4, g_rms),
            math.log1p(jerk_g),
            crest_g,
        ]
        + [p / pta for p in ps_a]
        + [p / ptm for p in ps_m]
        + [p / ptg for p in ps_g]
        + _acf(a_par)
        + _acf(amag)
        + _acf(gmag)
    )
    return TitanFeatureVector(
        features=feats,
        posture_eg=(eg_s[0], eg_s[1], eg_s[2]),
        has_gyro=True,
        orientation_mode=OrientationMode.MOUNT_INVARIANT,
    )


@dataclass(frozen=True)
class TitanPrototype:
    """Single compact class prototype stored in Fisher-whitened + posture space."""

    unit_emb: list[float]
    weighted_z: list[float]
    posture_eg: tuple[float, float, float]


@dataclass(frozen=True)
class TitanClassLimits:
    """Per-class open-set calibration limits fitted strictly on calibration subjects."""

    n_cal: int
    min_score: float
    min_margin: float
    max_z_rms: float


@dataclass(frozen=True)
class TitanPrototypeBundle:
    """Fitted STRAP TITAN model bundle (serializable, bounded RAM, zero external deps)."""

    mu: list[float]
    sd: list[float]
    fw: list[float]
    w_global: list[float]
    prototypes: dict[str, list[TitanPrototype]]
    dist_lambda: float
    gamma_posture: float
    top_k: int
    limits: dict[str, TitanClassLimits] = field(default_factory=dict)


@dataclass(frozen=True)
class TitanCandidate:
    """Ranked sport or exercise prediction candidate with probability and OOD radius."""

    label: str
    probability: float
    score: float
    z_rms: float


@dataclass(frozen=True)
class TitanPrediction:
    """Calibrated TITAN prediction with top-1/margin, confidence, OOD diagnostics, and top-k."""

    accepted_label: str | None
    top_label: str
    score: float
    margin: float
    probability: float
    z_rms: float
    rejected_reason: str | None
    top_candidates: tuple[TitanCandidate, ...] = ()
    all_probabilities: dict[str, float] | None = None


def _kmedoids_prototypes(items: Sequence[TitanPrototype], k_max: int) -> list[TitanPrototype]:
    """Deterministic farthest-first k-Medoids guaranteeing `1 <= len(out) <= k_max`."""
    n = len(items)
    if n <= 0:
        return []
    k_cap = max(1, k_max)
    if n <= k_cap:
        return list(items)
    d = len(items[0].unit_emb)
    mean_u = _l2_normalize([statistics.fmean(it.unit_emb[j] for it in items) for j in range(d)])
    first = max(range(n), key=lambda i: sum(items[i].unit_emb[j] * mean_u[j] for j in range(d)))
    centers = [items[first].unit_emb]
    chosen = {first}
    for _ in range(k_cap - 1):
        nxt = min(
            (i for i in range(n) if i not in chosen),
            key=lambda i: max(sum(items[i].unit_emb[j] * c[j] for j in range(d)) for c in centers),
        )
        chosen.add(nxt)
        centers.append(items[nxt].unit_emb)
    out: list[TitanPrototype] = []
    for _ in range(5):
        buckets: list[list[TitanPrototype]] = [[] for _ in range(len(centers))]
        for it in items:
            bi = max(range(len(centers)), key=lambda ci: sum(it.unit_emb[j] * centers[ci][j] for j in range(d)))
            buckets[bi].append(it)
        out = []
        for ci, b in enumerate(buckets):
            if b:
                ue = _l2_normalize([statistics.fmean(x.unit_emb[j] for x in b) for j in range(d)])
                wz = [statistics.fmean(x.weighted_z[j] for x in b) for j in range(d)]
                eg = tuple(_l2_normalize([statistics.fmean(x.posture_eg[k] for x in b) for k in range(3)]))
                out.append(TitanPrototype(unit_emb=ue, weighted_z=wz, posture_eg=(eg[0], eg[1], eg[2])))
            else:
                out.append(items[sorted(chosen)[ci]])
        centers = [p.unit_emb for p in out]
    return out[:k_cap]


def fit_titan_classifier(
    samples_by_label: dict[str, Sequence[TitanFeatureVector]],
    *,
    k_per_class: int = 16,
    floor_w: float = 0.40,
    cap_w: float = 2.40,
    dist_lambda: float = 0.08,
    gamma_posture: float = 0.45,
    top_k: int = 3,
) -> TitanPrototypeBundle:
    """Fit regularized Fisher-weighted multi-prototype classifier strictly on training data."""
    non_empty = {c: list(vs) for c, vs in sorted(samples_by_label.items()) if vs}
    all_fv = [fv for vs in non_empty.values() for fv in vs]
    if not all_fv:
        return TitanPrototypeBundle([], [], [], [], {}, dist_lambda, gamma_posture, top_k, {})
    d = len(all_fv[0].features)
    schema = (d, all_fv[0].has_gyro, all_fv[0].orientation_mode)
    if d == 0 or any((len(fv.features), fv.has_gyro, fv.orientation_mode) != schema for fv in all_fv):
        return TitanPrototypeBundle([], [], [], [], {}, dist_lambda, gamma_posture, top_k, {})
    mu = [statistics.fmean(fv.features[i] for fv in all_fv) for i in range(d)]
    sd = [max(1e-6, math.sqrt(statistics.fmean((fv.features[i] - mu[i]) ** 2 for fv in all_fv))) for i in range(d)]
    z_by = {
        c: [([(fv.features[i] - mu[i]) / sd[i] for i in range(d)], fv.posture_eg) for fv in vs]
        for c, vs in non_empty.items()
    }
    c_means = {c: [statistics.fmean(z[i] for z, _ in zs) for i in range(d)] for c, zs in z_by.items()}
    g_mean = [statistics.fmean(z[i] for zs in z_by.values() for z, _ in zs) for i in range(d)]
    n_tot = max(1, len(all_fv))
    prior = max(0.20, min(1.0, 24.0 / n_tot))
    fw: list[float] = []
    for i in range(d):
        if sd[i] <= 1e-5:
            fw.append(0.0)
            continue
        b_var = sum(len(z_by[c]) * (c_means[c][i] - g_mean[i]) ** 2 for c in z_by) / n_tot
        w_var = sum(sum((z[i] - c_means[c][i]) ** 2 for z, _ in z_by[c]) for c in z_by) / n_tot
        fw.append(min(cap_w, max(floor_w, math.sqrt(b_var / (w_var + prior)))))

    w_by = {c: [([z[i] * fw[i] for i in range(d)], eg) for z, eg in zs] for c, zs in z_by.items()}
    w_global = [statistics.fmean(w[i] for ws in w_by.values() for w, _ in ws) for i in range(d)]
    prototypes: dict[str, list[TitanPrototype]] = {}
    for c, ws in w_by.items():
        items = [
            TitanPrototype(
                unit_emb=_l2_normalize([w[i] - w_global[i] for i in range(d)]),
                weighted_z=w,
                posture_eg=eg,
            )
            for w, eg in ws
        ]
        prototypes[c] = _kmedoids_prototypes(items, k_max=k_per_class)
    return TitanPrototypeBundle(
        mu=mu,
        sd=sd,
        fw=fw,
        w_global=w_global,
        prototypes=prototypes,
        dist_lambda=dist_lambda,
        gamma_posture=gamma_posture,
        top_k=max(1, top_k),
        limits={},
    )


def score_titan_classifier(
    sample: TitanFeatureVector,
    bundle: TitanPrototypeBundle,
    *,
    overlay: "TitanPersonalizationOverlay | None" = None,
    use_calibrated_limits: bool = True,
    fallback_min_score: float = -10.0,
    fallback_min_margin: float = 0.0,
    fallback_max_z_rms: float = 1e6,
) -> TitanPrediction:
    """Score a sample against TITAN class prototypes (plus optional reversible personalization overlay)."""
    d = len(bundle.mu)
    if d == 0 or not bundle.prototypes:
        return TitanPrediction(None, "unknown", 0.0, 0.0, 0.0, 0.0, "empty_model")
    if len(sample.features) != d:
        return TitanPrediction(None, "unknown", 0.0, 0.0, 0.0, 0.0, "feature_schema_mismatch")
    w = [((sample.features[i] - bundle.mu[i]) / max(1e-6, bundle.sd[i])) * bundle.fw[i] for i in range(d)]
    e = _l2_normalize([w[i] - bundle.w_global[i] for i in range(d)])
    eg = sample.posture_eg

    scored: list[tuple[str, float, float]] = []
    for cls, protos in bundle.prototypes.items():
        cand = list(protos)
        if overlay is not None:
            cand.extend(overlay.prototypes_for(cls))
        sims: list[float] = []
        min_d = 1e9
        for p in cand:
            cos_sim = sum(e[j] * p.unit_emb[j] for j in range(d))
            z_rms = math.sqrt(statistics.fmean((w[j] - p.weighted_z[j]) ** 2 for j in range(d)))
            if z_rms < min_d:
                min_d = z_rms
            p_dot = eg[0] * p.posture_eg[0] + eg[1] * p.posture_eg[1] + eg[2] * p.posture_eg[2]
            sims.append(cos_sim - bundle.dist_lambda * z_rms + bundle.gamma_posture * p_dot)
        sims.sort(reverse=True)
        k_use = min(bundle.top_k, len(sims))
        scored.append((cls, statistics.fmean(sims[:k_use]), min_d))

    scored.sort(key=lambda item: item[1], reverse=True)
    top_cls, top_sc, top_z = scored[0]
    second_sc = scored[1][1] if len(scored) > 1 else top_sc - 1.0
    margin = top_sc - second_sc

    exps = [math.exp(min(30.0, (sc - top_sc) * 10.0)) for _, sc, _ in scored]
    prob = exps[0] / max(1e-12, sum(exps))

    lim = bundle.limits.get(top_cls) if use_calibrated_limits else None
    if lim is not None and lim.n_cal >= 3:
        min_sc, min_mar, max_z = lim.min_score, lim.min_margin, lim.max_z_rms
    else:
        min_sc, min_mar, max_z = fallback_min_score, fallback_min_margin, fallback_max_z_rms

    reason: str | None = None
    if use_calibrated_limits and (lim is None or lim.n_cal < 3):
        reason = "uncalibrated_class"
    elif top_sc < min_sc:
        reason = "low_similarity"
    elif margin < min_mar:
        reason = "low_margin"
    elif top_z > max_z:
        reason = "ood_z_radius"

    return TitanPrediction(
        accepted_label=(top_cls if reason is None else None),
        top_label=top_cls,
        score=top_sc,
        margin=margin,
        probability=prob,
        z_rms=top_z,
        rejected_reason=reason,
        top_candidates=tuple(
            TitanCandidate(label=cls_i, probability=exps[idx] / max(1e-12, sum(exps)), score=sc_i, z_rms=z_i)
            for idx, (cls_i, sc_i, z_i) in enumerate(scored[:3])
        ),
    )


def calibrate_titan_classifier(
    bundle: TitanPrototypeBundle,
    calibration_rows: Sequence[tuple[str, TitanFeatureVector]],
    *,
    ood_rows: Sequence[TitanFeatureVector] = (),
    score_quantile: float = 0.08,
    margin_quantile: float = 0.08,
    z_quantile: float = 0.95,
) -> TitanPrototypeBundle:
    """Fit open-set acceptance gates strictly on calibration subjects + optional negative OOD stream."""
    correct: dict[str, list[tuple[float, float, float]]] = {c: [] for c in bundle.prototypes}
    for label, fv in calibration_rows:
        if label not in correct:
            continue
        pred = score_titan_classifier(fv, bundle, use_calibrated_limits=False)
        if pred.top_label == label:
            correct[label].append((pred.score, pred.margin, pred.z_rms))

    ood_max_score = -10.0
    valid_ood_rows = (fv for fv in ood_rows if len(fv.features) == len(bundle.mu))
    ood_scores = [score_titan_classifier(fv, bundle, use_calibrated_limits=False).score for fv in valid_ood_rows]
    if ood_scores:
        ood_max_score = max(ood_scores)

    def _q(vals: list[float], q: float) -> float:
        s = sorted(vals)
        return s[min(len(s) - 1, max(0, math.ceil(len(s) * q) - 1))]

    limits: dict[str, TitanClassLimits] = {}
    for cls, rows in correct.items():
        if len(rows) < 3:
            continue
        min_sc = max(ood_max_score + 1e-4, _q([r[0] for r in rows], score_quantile))
        min_mar = max(0.0, _q([r[1] for r in rows], margin_quantile))
        max_z = max(0.5, _q([r[2] for r in rows], z_quantile))
        limits[cls] = TitanClassLimits(n_cal=len(rows), min_score=min_sc, min_margin=min_mar, max_z_rms=max_z)

    return TitanPrototypeBundle(
        mu=bundle.mu,
        sd=bundle.sd,
        fw=bundle.fw,
        w_global=bundle.w_global,
        prototypes=bundle.prototypes,
        dist_lambda=bundle.dist_lambda,
        gamma_posture=bundle.gamma_posture,
        top_k=bundle.top_k,
        limits=limits,
    )


class TitanPersonalizationOverlay:
    """Bounded, reversible local personalization buffer from user-confirmed sessions."""

    def __init__(self, bundle: TitanPrototypeBundle, *, max_per_class: int = 6) -> None:
        self._bundle = bundle
        self._max_per_class = max(1, max_per_class)
        self._by_label: dict[str, list[TitanPrototype]] = {}

    def record_confirmed_example(self, label: str, sample: TitanFeatureVector, *, user_confirmed: bool) -> bool:
        """Accept only explicit user-confirmed examples; ignores auto/unconfirmed predictions."""
        if not user_confirmed or not label or label == "unknown":
            return False
        d = len(self._bundle.mu)
        if d == 0 or len(sample.features) != d:
            return False
        w = [
            ((sample.features[i] - self._bundle.mu[i]) / max(1e-6, self._bundle.sd[i])) * self._bundle.fw[i]
            for i in range(d)
        ]
        ue = _l2_normalize([w[i] - self._bundle.w_global[i] for i in range(d)])
        proto = TitanPrototype(unit_emb=ue, weighted_z=w, posture_eg=sample.posture_eg)
        buf = self._by_label.setdefault(label, [])
        buf.append(proto)
        if len(buf) > self._max_per_class:
            del buf[0]
        return True

    def prototypes_for(self, label: str) -> list[TitanPrototype]:
        return list(self._by_label.get(label, ()))

    def total_exemplars(self) -> int:
        return sum(len(v) for v in self._by_label.values())

    def reset_personalization(self) -> None:
        self._by_label.clear()


@dataclass
class UnknownCluster:
    """Recurring unlabeled motion pattern discovered locally; never assigned a speculative sport name."""

    cluster_id: int
    centroid: list[float]
    count: int
    last_seen_unix: int


class TitanUnknownDiscoveryTracker:
    """Local bounded-memory clustering over sustained rejected/unknown active bouts."""

    def __init__(self, *, similarity_threshold: float = 0.82, max_clusters: int = 16) -> None:
        self.similarity_threshold = similarity_threshold
        self.max_clusters = max(1, max_clusters)
        self.clusters: list[UnknownCluster] = []
        self._next_id = 1

    def observe_unknown_bout(
        self, fv: TitanFeatureVector, *, duration_s: int, seen_unix: int
    ) -> UnknownCluster | None:
        if duration_s < 180 or not fv.features:
            return None
        emb = _l2_normalize(fv.features)
        best_c: UnknownCluster | None = None
        best_sim = -1.0
        for c in self.clusters:
            if len(c.centroid) != len(emb):
                continue
            sim = sum(a * b for a, b in zip(emb, c.centroid))
            if sim > best_sim:
                best_sim = sim
                best_c = c
        if best_c is not None and best_sim >= self.similarity_threshold:
            n1 = best_c.count
            merged = _l2_normalize([(best_c.centroid[i] * n1 + emb[i]) / (n1 + 1) for i in range(len(emb))])
            best_c.centroid = merged
            best_c.count = n1 + 1
            best_c.last_seen_unix = seen_unix
            return best_c
        if len(self.clusters) >= self.max_clusters:
            victim = min(self.clusters, key=lambda c: (c.count, c.last_seen_unix))
            self.clusters.remove(victim)
        created = UnknownCluster(cluster_id=self._next_id, centroid=emb, count=1, last_seen_unix=seen_unix)
        self._next_id += 1
        self.clusters.append(created)
        return created


class LifecycleState(str, Enum):
    STATIONARY_REST = "stationary_rest"
    ORDINARY_MOVEMENT = "ordinary_movement"
    CANDIDATE_WORKOUT = "candidate_workout"
    CONFIRMED_WORKOUT = "confirmed_workout"
    TEMPORARY_PAUSE = "temporary_pause"
    RESUMED_WORKOUT = "resumed_workout"
    TRANSITION_PENDING = "transition_pending"
    ENDED_WORKOUT = "ended_workout"
    UNKNOWN_MOVEMENT = "unknown_movement"


@dataclass(frozen=True)
class MultisportSegment:
    sport: TitanSportSublabel
    family: TitanActivityFamily
    start_unix: int
    end_unix: int
    confirmed_unix: int | None
    confidence: float


@dataclass
class _SportVotes:
    count: int = 0
    total: float = 0.0

    def add(self, confidence: float) -> None:
        self.count += 1
        self.total += confidence


class TitanMultisportStateMachine:
    """Gap-aware causal 9-state 24h & multisport lifecycle FSM (CP86/87/105 hardened).

    Prevents alternating label flapping from forcing spurious splits, breaks cleanly across
    any missing second, and uses deterministic `(count, score_sum, sport_name)` ties.
    """

    def __init__(
        self,
        *,
        confirm_active_s: int = 75,
        pause_grace_s: int = 90,
        max_gap_s: int = 90,
        transition_confirm_s: int = 90,
    ) -> None:
        self.confirm_active_s = max(30, confirm_active_s)
        self.pause_grace_s = max(30, pause_grace_s)
        # max_gap_s remains a compatible argument. Only observed pauses have grace.
        self.transition_confirm_s = max(45, transition_confirm_s)
        self.state: LifecycleState = LifecycleState.STATIONARY_REST
        self.completed: list[MultisportSegment] = []
        self._last_unix: int | None = None
        self._start_unix: int | None = None
        self._confirmed_unix: int | None = None
        self._last_active_unix: int | None = None
        self._active_s: int = 0
        self._votes: dict[TitanSportSublabel, _SportVotes] = {}
        self._shift_label: TitanSportSublabel | None = None
        self._shift_start: int | None = None
        self._shift_s: int = 0
        self._shift_votes = _SportVotes()

    def _winning_sport(self, votes: dict[TitanSportSublabel, _SportVotes]) -> tuple[TitanSportSublabel, float]:
        if not votes:
            return TitanSportSublabel.UNKNOWN, 0.0
        best_s, vals = max(
            votes.items(),
            key=lambda kv: (kv[1].count, kv[1].total, kv[0].value),
        )
        return best_s, vals.total / vals.count

    def _close_current(self) -> None:
        if (
            self._confirmed_unix is not None
            and self._start_unix is not None
            and self._last_active_unix is not None
            and self._last_active_unix > self._start_unix
        ):
            sport, conf = self._winning_sport(self._votes)
            self.completed.append(
                MultisportSegment(
                    sport=sport,
                    family=SPORT_TO_FAMILY[sport],
                    start_unix=self._start_unix,
                    end_unix=self._last_active_unix,
                    confirmed_unix=self._confirmed_unix,
                    confidence=conf,
                )
            )
        self._start_unix = None
        self._confirmed_unix = None
        self._last_active_unix = None
        self._active_s = 0
        self._votes.clear()
        self._clear_shift()

    def _clear_shift(self) -> None:
        self._shift_label = None
        self._shift_start = None
        self._shift_s = 0
        self._shift_votes = _SportVotes()

    def step(
        self,
        *,
        window_start_unix: int,
        window_end_unix: int,
        active: bool,
        sport: TitanSportSublabel,
        confidence: float,
        reconnected: bool = False,
    ) -> LifecycleState:
        # Reject before advancing the cursor so a corrected replay can qualify.
        if active and not (0.0 <= confidence <= 1.0):
            return self.state
        if window_end_unix < window_start_unix:
            return self.state
        # The reconnect marker belongs to the window's first second. An
        # overlapping replay can contribute its unseen tail, not its old marker.
        if self._last_unix is not None:
            if window_end_unix <= self._last_unix:
                return self.state
            if window_start_unix > self._last_unix and (
                reconnected or window_start_unix > self._last_unix + 1
            ):
                self._close_current()
                self.state = LifecycleState.STATIONARY_REST
            window_start_unix = max(window_start_unix, self._last_unix + 1)
        dur = window_end_unix - window_start_unix + 1
        self._last_unix = window_end_unix

        if not active:
            self._clear_shift()
            if self._confirmed_unix is not None and self._last_active_unix is not None:
                if (window_end_unix - self._last_active_unix) <= self.pause_grace_s:
                    self.state = LifecycleState.TEMPORARY_PAUSE
                else:
                    self._close_current()
                    self.state = LifecycleState.ENDED_WORKOUT
            else:
                self._close_current()
                self.state = LifecycleState.STATIONARY_REST
            return self.state

        if self._start_unix is None:
            self._start_unix = window_start_unix
            self._active_s = 0
        self._last_active_unix = window_end_unix
        self._active_s += dur

        if self._confirmed_unix is None:
            if sport == TitanSportSublabel.UNKNOWN and confidence < 0.35:
                self.state = LifecycleState.UNKNOWN_MOVEMENT
            else:
                self._votes.setdefault(sport, _SportVotes()).add(confidence)
                if self._active_s >= self.confirm_active_s:
                    self._confirmed_unix = window_end_unix
                    self.state = LifecycleState.CONFIRMED_WORKOUT
                else:
                    self.state = (
                        LifecycleState.CANDIDATE_WORKOUT if self._active_s >= 30 else LifecycleState.ORDINARY_MOVEMENT
                    )
            return self.state

        if self.state == LifecycleState.TEMPORARY_PAUSE:
            self.state = LifecycleState.RESUMED_WORKOUT
        else:
            self.state = LifecycleState.CONFIRMED_WORKOUT

        dom_sport, _ = self._winning_sport(self._votes)
        if sport != dom_sport and sport != TitanSportSublabel.UNKNOWN:
            # Stable shift only: oscillating different candidate resets counter (CP86 protection).
            if self._shift_label == sport:
                self._shift_s += dur
                self._shift_votes.add(confidence)
                self.state = LifecycleState.TRANSITION_PENDING
                if self._shift_s >= self.transition_confirm_s and self._shift_start is not None:
                    prev_end = max(self._start_unix + 1, self._shift_start - 1)
                    prev_conf = self._winning_sport(self._votes)[1]
                    self.completed.append(
                        MultisportSegment(
                            sport=dom_sport,
                            family=SPORT_TO_FAMILY[dom_sport],
                            start_unix=self._start_unix,
                            end_unix=prev_end,
                            confirmed_unix=self._confirmed_unix,
                            confidence=prev_conf,
                        )
                    )
                    self._start_unix = self._shift_start
                    self._confirmed_unix = window_end_unix
                    self._votes = {sport: self._shift_votes}
                    self._clear_shift()
                    self.state = LifecycleState.CONFIRMED_WORKOUT
            else:
                self._shift_label = sport
                self._shift_start = window_start_unix
                self._shift_s = dur
                self._shift_votes = _SportVotes(1, confidence)
                self.state = LifecycleState.TRANSITION_PENDING
        else:
            self._clear_shift()
            if sport != TitanSportSublabel.UNKNOWN:
                self._votes.setdefault(sport, _SportVotes()).add(confidence)
        return self.state

    def finalize(self) -> list[MultisportSegment]:
        self._close_current()
        self._last_unix = None
        if self.completed:
            self.state = LifecycleState.ENDED_WORKOUT
        return list(self.completed)


# ---------------------------------------------------------------------------
# TITAN V2: Pure-Stdlib Gravity-Aligned Features, ExtraTrees+Mahalanobis OOD,
# Causal HMM Sport Filtering, and Stage E Physics-Fused Rep Counting
# ---------------------------------------------------------------------------

def _quantile_sorted(sorted_vals: Sequence[float], q: float) -> float:
    n = len(sorted_vals)
    if n == 0:
        return 0.0
    pos = max(0.0, min(1.0, q)) * (n - 1)
    lo = int(math.floor(pos))
    hi = min(n - 1, lo + 1)
    frac = pos - lo
    return sorted_vals[lo] * (1.0 - frac) + sorted_vals[hi] * frac


def _smooth_boxcar(sig: Sequence[float], hz: float, win_s: float) -> list[float]:
    n = len(sig)
    if n == 0:
        return []
    w = max(3, int(round(win_s * hz)) | 1)
    pad = w // 2
    padded = [sig[0]] * pad + list(sig) + [sig[-1]] * pad
    pref = [0.0] * (len(padded) + 1)
    acc = 0.0
    for i, v in enumerate(padded):
        acc += v
        pref[i + 1] = acc
    inv_w = 1.0 / w
    return [(pref[i + w] - pref[i]) * inv_w for i in range(n)]


def _acf_peak_period(sig: Sequence[float], hz: float, min_s: float = 0.8, max_s: float = 4.2) -> tuple[float, float]:
    n = len(sig)
    if n < 12 or hz <= 0.0:
        return 0.0, 0.0
    mu = statistics.fmean(sig)
    c = [v - mu for v in sig]
    e = sum(v * v for v in c)
    if e <= 1e-9:
        return 0.0, 0.0
    lo = max(3, int(round(min_s * hz)))
    hi = min(n - 3, int(round(max_s * hz)))
    if hi <= lo:
        return 0.0, 0.0
    step = max(1, int(round(hz / 25.0)))
    best_r, best_lag = 0.0, lo
    for lag in range(lo, hi + 1, step):
        r = sum(c[i] * c[i - lag] for i in range(lag, n)) / e
        if r > best_r:
            best_r, best_lag = r, lag
    return best_r, best_lag / hz


def _dft_spectral_profile(
    sig: Sequence[float],
    hz: float,
    *,
    f_min: float = 0.2,
    f_max: float = 6.5,
) -> tuple[float, float, float, float, float, float, float]:
    """Deterministic zero-numpy DFT profile: (dom_hz, norm_entropy, low_025_075, walk_080_195, hi_220_650, cyc_080_180, purity)."""
    n = len(sig)
    if n < 10 or hz <= 0.0:
        return 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0
    # Downsample long 50/100Hz signals gently to <= 16 Hz for fast exact <7Hz spectrum
    stride = max(1, int(hz // 16.0))
    if stride > 1:
        s = [statistics.fmean(sig[i : min(n, i + stride)]) for i in range(0, n, stride)]
        eff_hz = hz / stride
    else:
        s = list(sig)
        eff_hz = hz
    m = len(s)
    if m < 8:
        return 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0
    mu = statistics.fmean(s)
    c = [v - mu for v in s]
    k_lo = max(1, int(math.ceil(f_min * m / eff_hz)))
    k_hi = min(m // 2, int(math.floor(min(f_max, eff_hz * 0.45) * m / eff_hz)))
    if k_hi < k_lo:
        return 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0
    freqs: list[float] = []
    powers: list[float] = []
    two_pi_over_m = 2.0 * math.pi / m
    for k in range(k_lo, k_hi + 1):
        re = 0.0
        im = 0.0
        w = two_pi_over_m * k
        for i, v in enumerate(c):
            ang = w * i
            re += v * math.cos(ang)
            im -= v * math.sin(ang)
        freqs.append(k * eff_hz / m)
        powers.append(re * re + im * im)
    tot = sum(powers)
    if tot <= 1e-12:
        return 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0
    best_i = max(range(len(powers)), key=lambda idx: powers[idx])
    dom_f = freqs[best_i]
    ent = -sum((p / tot) * math.log((p / tot) + 1e-12) for p in powers) / math.log(max(2, len(powers)))
    p_row = sum(p for f, p in zip(freqs, powers) if 0.25 <= f <= 0.75) / tot
    p_walk = sum(p for f, p in zip(freqs, powers) if 0.80 <= f <= 1.95) / tot
    p_hi = sum(p for f, p in zip(freqs, powers) if 2.20 <= f <= 6.50) / tot
    p_cyc = sum(p for f, p in zip(freqs, powers) if 0.80 <= f <= 1.80) / tot
    purity = powers[best_i] / tot
    return dom_f, ent, p_row, p_walk, p_hi, p_cyc, purity


def _dft_spectral_summary(
    sig: Sequence[float],
    hz: float,
    *,
    f_min: float = 0.2,
    f_max: float = 6.0,
) -> tuple[float, float, float, float, float]:
    """Deterministic zero-numpy DFT summary: (dom_hz, norm_entropy, low_band, mid_band, peak_purity)."""
    dom_f, ent, p_row, _, _, p_cyc, purity = _dft_spectral_profile(sig, hz, f_min=f_min, f_max=f_max)
    return dom_f, ent, p_row, p_cyc, purity


def _dominant_perp_axis(
    dx: Sequence[float],
    dy: Sequence[float],
    dz: Sequence[float],
    eg: tuple[float, float, float],
) -> tuple[list[float], list[float], float]:
    """Project dynamic accel perpendicular to gravity and find dominant horizontal PCA axis + linearity."""
    m = len(dx)
    a_par = [dx[i] * eg[0] + dy[i] * eg[1] + dz[i] * eg[2] for i in range(m)]
    px = [dx[i] - a_par[i] * eg[0] for i in range(m)]
    py = [dy[i] - a_par[i] * eg[1] for i in range(m)]
    pz = [dz[i] - a_par[i] * eg[2] for i in range(m)]
    eh1, lam1 = _dominant_pca_axis(px, py, pz)
    tot_h = max(1e-8, statistics.fmean(px[i] ** 2 + py[i] ** 2 + pz[i] ** 2 for i in range(m)))
    linearity = min(1.0, lam1 / tot_h)
    a_h1 = [px[i] * eh1[0] + py[i] * eh1[1] + pz[i] * eh1[2] for i in range(m)]
    return a_par, a_h1, linearity


def extract_titan_cardio_features_v2(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    sample_rate_hz: float = 25.0,
    orientation_mode: OrientationMode = OrientationMode.MOUNT_INVARIANT,
) -> TitanFeatureVector:
    """Extract TITAN V2+ 48-D (6-axis) or 33-D (accel-only) bias-invariant gravity-aligned cardio features."""
    n = min(len(ax), len(ay), len(az))
    has_g = (
        gx_dps is not None
        and gy_dps is not None
        and gz_dps is not None
        and min(len(gx_dps), len(gy_dps), len(gz_dps)) >= n
    )
    if n < 12 or sample_rate_hz <= 0.0:
        return TitanFeatureVector(
            features=[0.0] * (48 if has_g else 33),
            posture_eg=(1.0, 0.0, 0.0),
            has_gyro=has_g,
            orientation_mode=orientation_mode,
        )

    mx, my, mz = statistics.fmean(ax[:n]), statistics.fmean(ay[:n]), statistics.fmean(az[:n])
    gm = max(1e-6, math.sqrt(mx * mx + my * my + mz * mz))
    eg = (mx / gm, my / gm, mz / gm)
    eg_s = sorted((abs(eg[0]), abs(eg[1]), abs(eg[2])), reverse=True)

    dx = [ax[i] - mx for i in range(n)]
    dy = [ay[i] - my for i in range(n)]
    dz = [az[i] - mz for i in range(n)]
    a_par, a_h1, h_linearity = _dominant_perp_axis(dx, dy, dz, eg)
    amag = [math.sqrt(dx[i] * dx[i] + dy[i] * dy[i] + dz[i] * dz[i]) for i in range(n)]
    araw = [math.sqrt(ax[i] * ax[i] + ay[i] * ay[i] + az[i] * az[i]) for i in range(n)]
    par_rms = math.sqrt(statistics.fmean(v * v for v in a_par))
    tot_rms = math.sqrt(statistics.fmean(v * v for v in amag))
    h_rms = math.sqrt(max(0.0, tot_rms * tot_rms - par_rms * par_rms))
    jerk_a = math.sqrt(statistics.fmean((amag[i] - amag[i - 1]) ** 2 for i in range(1, n))) if n > 1 else 0.0
    araw_rms = math.sqrt(statistics.fmean(v * v for v in araw))
    crest_a = max(araw) / max(1e-6, araw_rms)

    # Low-pass gravity tilt excursion over ~0.8s
    win = max(3, int(round(0.8 * sample_rate_hz)))
    bx = _smooth_boxcar(ax[:n], sample_rate_hz, 0.8)
    by = _smooth_boxcar(ay[:n], sample_rate_hz, 0.8)
    bz = _smooth_boxcar(az[:n], sample_rate_hz, 0.8)
    half = win // 2
    lo_b, hi_b = min(half, n - 1), max(min(half, n - 1) + 1, n - half)
    cos_t = sorted(
        max(
            -1.0,
            min(
                1.0,
                (bx[i] * eg[0] + by[i] * eg[1] + bz[i] * eg[2])
                / max(1e-6, math.sqrt(bx[i] ** 2 + by[i] ** 2 + bz[i] ** 2)),
            ),
        )
        for i in range(lo_b, hi_b)
    )
    tilt_deg = math.degrees(math.acos(_quantile_sorted(cos_t, 0.05)) - math.acos(_quantile_sorted(cos_t, 0.95)))

    ap_s = sorted(a_par)
    p95, p05 = _quantile_sorted(ap_s, 0.95), _quantile_sorted(ap_s, 0.05)
    a_asym = (p95 - abs(p05)) / max(1e-4, p95 + abs(p05))
    ap_var = max(1e-8, par_rms * par_rms)
    a_kurt = min(12.0, statistics.fmean(v**4 for v in a_par) / (ap_var * ap_var) - 3.0)
    quiet_frac = sum(1 for v in amag if v < 0.04) / n

    dom_f, spec_ent, p_row, p_walk, p_hi, _, _ = _dft_spectral_profile(a_par, sample_rate_hz, f_min=0.2, f_max=6.5)
    m_dom_f, m_ent, m_row, m_walk, m_hi, _, _ = _dft_spectral_profile(amag, sample_rate_hz, f_min=0.2, f_max=6.5)
    _, _, _, _, _, _, h1_purity = _dft_spectral_profile(a_h1, sample_rate_hz, f_min=0.2, f_max=6.5)
    step_acf_r, step_acf_period = _acf_peak_period(amag, sample_rate_hz, min_s=0.45, max_s=1.25)

    lags_s = (0.3, 0.5, 0.8, 1.2, 2.0)
    c_ap = [v - statistics.fmean(a_par) for v in a_par]
    e_ap = sum(v * v for v in c_ap)
    acf_par = []
    for s in lags_s:
        lag = int(round(s * sample_rate_hz))
        acf_par.append(sum(c_ap[i] * c_ap[i - lag] for i in range(lag, n)) / e_ap if n > lag > 0 and e_ap > 1e-9 else 0.0)

    feat_a = [
        eg_s[0], eg_s[1], eg_s[2],
        math.log1p(gm),
        math.log1p(tot_rms), math.log1p(par_rms), math.log1p(h_rms), par_rms / max(1e-4, tot_rms),
        math.log1p(jerk_a), crest_a,
        tilt_deg / 180.0, h_linearity, a_asym, a_kurt, quiet_frac,
        dom_f, spec_ent, p_row, p_walk, p_hi,
        m_dom_f, m_ent, m_row, m_walk, m_hi,
        *acf_par,
        step_acf_r, step_acf_period, h1_purity,
    ]
    if not has_g or gx_dps is None or gy_dps is None or gz_dps is None:
        return TitanFeatureVector(feat_a, eg, False, orientation_mode)

    # Bias-invariant centered AC gyroscope features (immune to MEMS zero-rate DC drift)
    gmx, gmy, gmz = statistics.fmean(gx_dps[:n]), statistics.fmean(gy_dps[:n]), statistics.fmean(gz_dps[:n])
    cgx = [gx_dps[i] - gmx for i in range(n)]
    cgy = [gy_dps[i] - gmy for i in range(n)]
    cgz = [gz_dps[i] - gmz for i in range(n)]

    g_par = [cgx[i] * eg[0] + cgy[i] * eg[1] + cgz[i] * eg[2] for i in range(n)]
    gp_rms = math.sqrt(statistics.fmean(v * v for v in g_par))
    g_perp_mag = [
        math.sqrt(
            (cgx[i] - g_par[i] * eg[0]) ** 2
            + (cgy[i] - g_par[i] * eg[1]) ** 2
            + (cgz[i] - g_par[i] * eg[2]) ** 2
        )
        for i in range(n)
    ]
    gmag_ac = [math.sqrt(cgx[i] * cgx[i] + cgy[i] * cgy[i] + cgz[i] * cgz[i]) for i in range(n)]
    gperp_rms = math.sqrt(statistics.fmean(v * v for v in g_perp_mag))
    g_tot_rms = max(1e-3, math.sqrt(gp_rms * gp_rms + gperp_rms * gperp_rms))
    jerk_g = math.sqrt(statistics.fmean((gmag_ac[i] - gmag_ac[i - 1]) ** 2 for i in range(1, n))) if n > 1 else 0.0
    crest_g = max(gmag_ac) / g_tot_rms if g_tot_rms > 0.5 else 1.0

    vg1, _ = _dominant_pca_axis(cgx, cgy, cgz)
    va1, _ = _dominant_pca_axis(dx, dy, dz)
    vg_grav = abs(vg1[0] * eg[0] + vg1[1] * eg[1] + vg1[2] * eg[2])
    vg_va = abs(vg1[0] * va1[0] + vg1[1] * va1[1] + vg1[2] * va1[2])

    gp_s = sorted(g_par)
    gp95, gp05 = _quantile_sorted(gp_s, 0.95), _quantile_sorted(gp_s, 0.05)
    g_asym = (gp95 - abs(gp05)) / max(1.0, gp95 + abs(gp05))
    a_dyn_rms = max(0.03, tot_rms)
    g_a_ratio = min(10.0, g_tot_rms / (100.0 * a_dyn_rms))

    blk = max(1, int(round(sample_rate_hz)))
    nb = n // blk
    if nb >= 3:
        g_1s = [
            math.sqrt(
                statistics.fmean(
                    gmag_ac[b * blk + j] * gmag_ac[b * blk + j]
                    for j in range(blk)
                )
            )
            for b in range(nb)
        ]
        mg1 = statistics.fmean(g_1s)
        g_cv = math.sqrt(statistics.fmean((v - mg1) ** 2 for v in g_1s)) / max(1.0, mg1)
    else:
        g_cv = 0.0

    g_dom_f, _, g_row, g_walk, g_hi, _, _ = _dft_spectral_profile(gmag_ac, sample_rate_hz, f_min=0.2, f_max=6.5)
    step_acf_g, _ = _acf_peak_period(gmag_ac, sample_rate_hz, min_s=0.45, max_s=1.25)

    feat_g = [
        math.log1p(g_tot_rms),
        gp_rms / g_tot_rms,
        gperp_rms / g_tot_rms,
        math.log1p(jerk_g),
        crest_g,
        vg_grav,
        vg_va,
        g_asym,
        g_a_ratio,
        g_cv,
        g_dom_f,
        g_row,
        g_walk,
        g_hi,
        step_acf_g,
    ]
    return TitanFeatureVector(feat_a + feat_g, eg, True, orientation_mode)


def extract_titan_gym_features_v2(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    sample_rate_hz: float = 50.0,
    orientation_mode: OrientationMode = OrientationMode.WRIST_STANDARD,
) -> TitanFeatureVector:
    """Extract TITAN V2 55-D (6-axis) or 37-D (accel-only) gravity-aligned gym features."""
    v1 = extract_titan_gym_features(
        ax, ay, az, gx_dps, gy_dps, gz_dps, sample_rate_hz=sample_rate_hz, orientation_mode=orientation_mode
    )
    n = min(len(ax), len(ay), len(az))
    has_g = v1.has_gyro
    if n < 12 or sample_rate_hz <= 0.0:
        pad = [0.0] * (18 if has_g else 8)
        return TitanFeatureVector(v1.features + pad, v1.posture_eg, has_g, orientation_mode)

    trim = int(0.10 * n) if n >= 120 else 0
    s0, s1 = trim, n - trim
    m = max(1, s1 - s0)
    if m < 10:
        pad = [0.0] * (18 if has_g else 8)
        return TitanFeatureVector(v1.features + pad, v1.posture_eg, has_g, orientation_mode)

    axc, ayc, azc = ax[s0:s1], ay[s0:s1], az[s0:s1]
    mx, my, mz = statistics.fmean(axc), statistics.fmean(ayc), statistics.fmean(azc)
    gm = max(1e-6, math.sqrt(mx * mx + my * my + mz * mz))
    eg = (mx / gm, my / gm, mz / gm)
    dx = [axc[i] - mx for i in range(m)]
    dy = [ayc[i] - my for i in range(m)]
    dz = [azc[i] - mz for i in range(m)]

    a_par, a_h1, h_linearity = _dominant_perp_axis(dx, dy, dz, eg)
    v_par_rms = max(1e-6, math.sqrt(statistics.fmean(v * v for v in a_par)))
    h1_rms = math.sqrt(statistics.fmean(v * v for v in a_h1))
    vh_ratio = min(4.0, v_par_rms / max(1e-4, h1_rms))
    acf_par, f_par = _acf_peak_period(a_par, sample_rate_hz, 0.7, 4.2)
    acf_h1, f_h1 = _acf_peak_period(a_h1, sample_rate_hz, 0.7, 4.2)
    signed_eg_z = abs(eg[2]) if orientation_mode == OrientationMode.MOUNT_INVARIANT else eg[2]
    a_par_skew = max(-4.0, min(4.0, statistics.fmean(v**3 for v in a_par) / max(1e-8, v_par_rms**3)))

    extra_a = [h_linearity, vh_ratio, acf_par, f_par, acf_h1, f_h1, signed_eg_z, a_par_skew]
    if not has_g or gx_dps is None or gy_dps is None or gz_dps is None:
        return TitanFeatureVector(v1.features + extra_a, eg, False, orientation_mode)

    gxc, gyc, gzc = gx_dps[s0:s1], gy_dps[s0:s1], gz_dps[s0:s1]
    eh1, _ = _dominant_pca_axis(
        [dx[i] - a_par[i] * eg[0] for i in range(m)],
        [dy[i] - a_par[i] * eg[1] for i in range(m)],
        [dz[i] - a_par[i] * eg[2] for i in range(m)],
    )
    eh2 = (
        eg[1] * eh1[2] - eg[2] * eh1[1],
        eg[2] * eh1[0] - eg[0] * eh1[2],
        eg[0] * eh1[1] - eg[1] * eh1[0],
    )
    g_par = [gxc[i] * eg[0] + gyc[i] * eg[1] + gzc[i] * eg[2] for i in range(m)]
    g_h1 = [gxc[i] * eh1[0] + gyc[i] * eh1[1] + gzc[i] * eh1[2] for i in range(m)]
    g_h2 = [gxc[i] * eh2[0] + gyc[i] * eh2[1] + gzc[i] * eh2[2] for i in range(m)]
    g_tot = max(1e-2, math.sqrt(statistics.fmean(gxc[i] ** 2 + gyc[i] ** 2 + gzc[i] ** 2 for i in range(m))))
    g_par_frac = math.sqrt(statistics.fmean(v * v for v in g_par)) / g_tot
    g_h1_frac = math.sqrt(statistics.fmean(v * v for v in g_h1)) / g_tot
    g_h2_frac = math.sqrt(statistics.fmean(v * v for v in g_h2)) / g_tot

    vg1, lam_g = _dominant_pca_axis(gxc, gyc, gzc)
    g_dom = [gxc[i] * vg1[0] + gyc[i] * vg1[1] + gzc[i] * vg1[2] for i in range(m)]
    acf_g, f_g = _acf_peak_period(g_dom, sample_rate_hz, 0.7, 4.2)
    g_linearity = min(1.0, lam_g / (g_tot * g_tot))

    rho = math.exp(-1.0 / (1.8 * sample_rate_hz))
    dt = 1.0 / sample_rate_hz
    val = 0.0
    ang: list[float] = []
    for gd in g_dom:
        val = rho * val + gd * dt
        ang.append(val)
    ang_s = sorted(ang)
    ang_rom = (_quantile_sorted(ang_s, 0.95) - _quantile_sorted(ang_s, 0.05)) / 180.0

    a_g_cross = statistics.fmean(
        abs(a_par[i]) * math.sqrt(
            (gxc[i] - g_par[i] * eg[0]) ** 2
            + (gyc[i] - g_par[i] * eg[1]) ** 2
            + (gzc[i] - g_par[i] * eg[2]) ** 2
        )
        for i in range(m)
    ) / (max(1e-4, v_par_rms) * g_tot)
    gd_s = sorted(g_dom)
    gp95, gp05 = _quantile_sorted(gd_s, 0.95), _quantile_sorted(gd_s, 0.05)
    g_asym = (gp95 - abs(gp05)) / max(1.0, gp95 + abs(gp05))
    _, _, _, _, g_purity = _dft_spectral_summary(g_dom, sample_rate_hz, f_min=0.2, f_max=5.0)

    extra_g = [
        g_par_frac,
        g_h1_frac,
        g_h2_frac,
        acf_g,
        f_g,
        g_linearity,
        min(2.0, ang_rom),
        min(2.0, a_g_cross),
        g_asym,
        g_purity,
    ]
    return TitanFeatureVector(v1.features + extra_a + extra_g, eg, True, orientation_mode)


@dataclass(frozen=True)
class TitanForestLimits:
    """Calibrated per-class open-set acceptance thresholds (probability, margin, Mahalanobis z_rms)."""

    min_prob: float
    min_margin: float
    max_z_rms: float
    n_cal: int


@dataclass
class TitanForestModel:
    """Compact quantized ExtraTrees + diagonal Mahalanobis OOD envelope (zero external deps)."""

    name: str
    version: str
    feature_dim: int
    has_gyro: bool
    classes: tuple[str, ...]
    # Compact trees: each tree is list of nodes; internal: [feat, thr, left, right], leaf: [p0_milli, ..., pC_milli]
    trees: tuple[tuple[tuple[float, ...], ...], ...]
    class_means: dict[str, tuple[float, ...]]
    class_inv_stds: dict[str, tuple[float, ...]]
    limits: dict[str, TitanForestLimits]


@dataclass
class TitanV2Bundle:
    """Complete serialized TITAN V2 bundle across 6-axis primary and accel-only fallbacks."""

    version: str
    sha256_manifest: dict[str, str]
    cardio_6axis: TitanForestModel | None = None
    cardio_accel: TitanForestModel | None = None
    gym_6axis: TitanForestModel | None = None
    gym_accel: TitanForestModel | None = None


def _parse_forest_model(raw: dict) -> TitanForestModel:
    return TitanForestModel(
        name=str(raw["name"]),
        version=str(raw["version"]),
        feature_dim=int(raw["feature_dim"]),
        has_gyro=bool(raw["has_gyro"]),
        classes=tuple(str(c) for c in raw["classes"]),
        trees=tuple(tuple(tuple(float(v) for v in node) for node in tree) for tree in raw["trees"]),
        class_means={str(k): tuple(float(v) for v in arr) for k, arr in raw["class_means"].items()},
        class_inv_stds={str(k): tuple(float(v) for v in arr) for k, arr in raw["class_inv_stds"].items()},
        limits={
            str(k): TitanForestLimits(
                min_prob=float(v["min_prob"]),
                min_margin=float(v["min_margin"]),
                max_z_rms=float(v["max_z_rms"]),
                n_cal=int(v["n_cal"]),
            )
            for k, v in raw["limits"].items()
        },
    )


def forest_model_to_dict(model: TitanForestModel) -> dict:
    """Serialize TitanForestModel deterministically for JSON export & Swift parity."""
    return {
        "name": model.name,
        "version": model.version,
        "feature_dim": model.feature_dim,
        "has_gyro": model.has_gyro,
        "classes": list(model.classes),
        "trees": [[list(node) for node in tree] for tree in model.trees],
        "class_means": {k: [round(v, 5) for v in arr] for k, arr in sorted(model.class_means.items())},
        "class_inv_stds": {k: [round(v, 5) for v in arr] for k, arr in sorted(model.class_inv_stds.items())},
        "limits": {
            k: {
                "min_prob": round(lim.min_prob, 4),
                "min_margin": round(lim.min_margin, 4),
                "max_z_rms": round(lim.max_z_rms, 4),
                "n_cal": lim.n_cal,
            }
            for k, lim in sorted(model.limits.items())
        },
    }


def load_titan_v2_bundle(path: str | Path) -> TitanV2Bundle:
    raw = json.loads(Path(path).read_text(encoding="utf-8"))
    return TitanV2Bundle(
        version=str(raw.get("version", "titan-v2.0")),
        sha256_manifest={str(k): str(v) for k, v in raw.get("sha256_manifest", {}).items()},
        cardio_6axis=_parse_forest_model(raw["cardio_6axis"]) if raw.get("cardio_6axis") else None,
        cardio_accel=_parse_forest_model(raw["cardio_accel"]) if raw.get("cardio_accel") else None,
        gym_6axis=_parse_forest_model(raw["gym_6axis"]) if raw.get("gym_6axis") else None,
        gym_accel=_parse_forest_model(raw["gym_accel"]) if raw.get("gym_accel") else None,
    )


_DEFAULT_V2_CACHE: TitanV2Bundle | None = None


def load_default_titan_v2_bundle() -> TitanV2Bundle | None:
    """Load the repo's validated default TITAN V2 JSON bundle if present."""
    global _DEFAULT_V2_CACHE
    if _DEFAULT_V2_CACHE is not None:
        return _DEFAULT_V2_CACHE
    bundle_path = Path(__file__).with_name("titan_v2_bundle.json")
    if not bundle_path.exists():
        return None
    _DEFAULT_V2_CACHE = load_titan_v2_bundle(bundle_path)
    return _DEFAULT_V2_CACHE


def _mahalanobis_z_rms(features: Sequence[float], mean: Sequence[float], inv_std: Sequence[float]) -> float:
    d = len(features)
    if d == 0 or len(mean) != d or len(inv_std) != d:
        return 0.0
    acc = 0.0
    for i in range(d):
        z = min(6.0, abs(features[i] - mean[i]) * inv_std[i])
        acc += z * z
    return math.sqrt(acc / d)


def score_titan_forest_v2(
    sample: TitanFeatureVector,
    model: TitanForestModel,
    *,
    personalization_bias: dict[str, float] | None = None,
    use_calibrated_limits: bool = True,
) -> TitanPrediction:
    """Score a V2 feature vector via pure-stdlib ExtraTrees + Mahalanobis OOD envelope + bounded personalization."""
    if not model.trees or not model.classes:
        return TitanPrediction(None, "unknown", 0.0, 0.0, 0.0, 0.0, "empty_model")
    if len(sample.features) != model.feature_dim:
        return TitanPrediction(None, "unknown", 0.0, 0.0, 0.0, 0.0, "feature_schema_mismatch")
    if any(not math.isfinite(x) for x in sample.features):
        return TitanPrediction(None, "unknown", 0.0, 0.0, 0.0, 0.0, "non_finite_features")

    nc = len(model.classes)
    sums = [0.0] * nc
    inv_nt = 1.0 / len(model.trees)
    feats = sample.features
    for tree in model.trees:
        idx = 0
        while True:
            node = tree[idx]
            if len(node) == nc:
                for c_i in range(nc):
                    sums[c_i] += node[c_i] * 0.001
                break
            f_idx = int(node[0])
            idx = int(node[2]) if feats[f_idx] <= node[1] else int(node[3])

    probs = [s * inv_nt for s in sums]
    # Bounded local personalization: gentle <= +/- 0.10 probability nudge, never overrides OOD radius!
    if personalization_bias:
        nudged = [max(0.0, p + max(-0.08, min(0.10, personalization_bias.get(cls_i, 0.0)))) for cls_i, p in zip(model.classes, probs)]
        pt = sum(nudged)
        if pt > 1e-9:
            probs = [v / pt for v in nudged]

    z_by_cls = {
        cls_i: _mahalanobis_z_rms(feats, model.class_means[cls_i], model.class_inv_stds[cls_i])
        for cls_i in model.classes
        if cls_i in model.class_means and cls_i in model.class_inv_stds
    }
    ranked = sorted(
        ((model.classes[i], probs[i], z_by_cls.get(model.classes[i], 0.0)) for i in range(nc)),
        key=lambda item: item[1],
        reverse=True,
    )
    top_cls, top_p, top_z = ranked[0]
    second_p = ranked[1][1] if len(ranked) > 1 else 0.0
    margin = top_p - second_p

    lim = model.limits.get(top_cls) if use_calibrated_limits else None
    reason: str | None = None
    if use_calibrated_limits and lim is not None:
        if top_p < lim.min_prob:
            reason = "low_probability"
        elif margin < lim.min_margin:
            reason = "low_margin"
        elif top_z > lim.max_z_rms:
            reason = "ood_z_radius"

    return TitanPrediction(
        accepted_label=(top_cls if reason is None else None),
        top_label=top_cls,
        score=top_p,
        margin=margin,
        probability=top_p,
        z_rms=top_z,
        rejected_reason=reason,
        top_candidates=tuple(
            TitanCandidate(label=cls_i, probability=p_i, score=p_i, z_rms=z_i)
            for cls_i, p_i, z_i in ranked[:3]
        ),
        all_probabilities={model.classes[i]: probs[i] for i in range(nc)},
    )


class TitanCausalHMMFilter:
    """Causal log-space HMM smoother over discrete sport predictions (deterministic replay parity)."""

    def __init__(self, states: Sequence[str], *, stay_prob: float = 0.88) -> None:
        self.states = tuple(states)
        n = max(1, len(self.states))
        off = (1.0 - stay_prob) / max(1, n - 1) if n > 1 else 0.0
        self._log_stay = math.log(max(1e-6, stay_prob))
        self._log_switch = math.log(max(1e-6, off)) if n > 1 else -30.0
        self._log_post = [-math.log(n)] * n

    def reset(self) -> None:
        n = max(1, len(self.states))
        self._log_post = [-math.log(n)] * n

    def step(self, probs_by_state: dict[str, float]) -> dict[str, float]:
        n = len(self.states)
        if n == 0:
            return {}
        new_log: list[float] = []
        for j, st in enumerate(self.states):
            cands = [
                self._log_post[i] + (self._log_stay if i == j else self._log_switch)
                for i in range(n)
            ]
            m = max(cands)
            log_pred = m + math.log(sum(math.exp(c - m) for c in cands))
            obs = max(1e-6, float(probs_by_state.get(st, 1e-6)))
            new_log.append(log_pred + math.log(obs))
        mx = max(new_log)
        exps = [math.exp(v - mx) for v in new_log]
        s = max(1e-12, sum(exps))
        self._log_post = [math.log(max(1e-12, e / s)) for e in exps]
        return {self.states[i]: exps[i] / s for i in range(n)}


def assess_r21_window_quality_v2(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    accel_rail_samples: int = 0,
    gyro_rail_samples: int = 0,
) -> tuple[bool, str | None, float]:
    """Stage A deterministic sensor quality check (continuity, saturation, gravity plausibility, dyn RMS)."""
    n = min(len(ax), len(ay), len(az))
    if n < 12:
        return False, "insufficient_samples", 0.0
    if any(not (math.isfinite(ax[i]) and math.isfinite(ay[i]) and math.isfinite(az[i])) for i in range(n)):
        return False, "non_finite_accel", 0.0
    if gx_dps is not None and gy_dps is not None and gz_dps is not None and min(len(gx_dps), len(gy_dps), len(gz_dps)) >= n:
        if any(not (math.isfinite(gx_dps[i]) and math.isfinite(gy_dps[i]) and math.isfinite(gz_dps[i])) for i in range(n)):
            return False, "non_finite_gyro", 0.0
    if accel_rail_samples / n > 0.02 or gyro_rail_samples / n > 0.02:
        return False, "sensor_rail_saturated", 0.0
    mx, my, mz = statistics.fmean(ax[:n]), statistics.fmean(ay[:n]), statistics.fmean(az[:n])
    gm = math.sqrt(mx * mx + my * my + mz * mz)
    if not (0.55 <= gm <= 1.45):
        return False, "gravity_implausible", 0.0
    dyn_rms = math.sqrt(
        statistics.fmean((ax[i] - mx) ** 2 + (ay[i] - my) ** 2 + (az[i] - mz) ** 2 for i in range(n))
    )
    return True, None, dyn_rms


def _find_peaks_1d(sig: Sequence[float], *, min_dist: int, min_prom: float) -> list[tuple[int, float]]:
    """Deterministic zero-scipy 1D peak & exact topological prominence finder."""
    n = len(sig)
    if n < 3:
        return []
    raw_idx = [i for i in range(1, n - 1) if sig[i] >= sig[i - 1] and sig[i] > sig[i + 1]]
    if not raw_idx:
        return []
    prom_ok: list[tuple[int, float]] = []
    for p in raw_idx:
        pk = sig[p]
        left_min = pk
        for j in range(p - 1, -1, -1):
            if sig[j] < left_min:
                left_min = sig[j]
            if sig[j] > pk:
                break
        right_min = pk
        for j in range(p + 1, n):
            if sig[j] < right_min:
                right_min = sig[j]
            if sig[j] > pk:
                break
        prom = pk - max(left_min, right_min)
        if prom >= min_prom:
            prom_ok.append((p, prom))
    # Greedy peak NMS sorted by peak value descending
    selected: list[tuple[int, float]] = []
    for idx, prom in sorted(prom_ok, key=lambda item: sig[item[0]], reverse=True):
        if all(abs(idx - s_idx) >= min_dist for s_idx, _ in selected):
            selected.append((idx, prom))
    selected.sort(key=lambda item: item[0])
    return selected


def count_reps_physics_v2(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    hz: float = 50.0,
    exercise_hint: str | None = None,
) -> tuple[int, dict]:
    """Stage E pure-stdlib physics-fused repetition counter and periodic set coherence validator."""
    n = min(len(ax), len(ay), len(az))
    if n < int(1.5 * hz) or hz <= 0.0:
        return 0, {"reason": "too_short", "is_periodic_set": False, "acf": 0.0, "ibi_cv": 1.0, "dyn_rms": 0.0}

    # Qualify against the original time base. A short native-rate gyro
    # prefix can look complete once acceleration has been decimated.
    has_g = (
        gx_dps is not None
        and gy_dps is not None
        and gz_dps is not None
        and min(len(gx_dps), len(gy_dps), len(gz_dps)) >= n
    )
    # Decimate high-rate IMU streams (>60 Hz -> ~50 Hz) identically across channels for fast Stage E parity
    if hz > 60.0:
        step = max(2, int(round(hz / 50.0)))
        m_dec = n // step
        if m_dec >= int(1.5 * (hz / step)):
            ax = [statistics.fmean(ax[i * step : (i + 1) * step]) for i in range(m_dec)]
            ay = [statistics.fmean(ay[i * step : (i + 1) * step]) for i in range(m_dec)]
            az = [statistics.fmean(az[i * step : (i + 1) * step]) for i in range(m_dec)]
            if has_g and gx_dps is not None and gy_dps is not None and gz_dps is not None:
                gx_dps = [statistics.fmean(gx_dps[i * step : (i + 1) * step]) for i in range(m_dec)]
                gy_dps = [statistics.fmean(gy_dps[i * step : (i + 1) * step]) for i in range(m_dec)]
                gz_dps = [statistics.fmean(gz_dps[i * step : (i + 1) * step]) for i in range(m_dec)]
            n = m_dec
            hz = hz / step

    mx, my, mz = statistics.fmean(ax[:n]), statistics.fmean(ay[:n]), statistics.fmean(az[:n])
    gm = max(1e-6, math.sqrt(mx * mx + my * my + mz * mz))
    eg = (mx / gm, my / gm, mz / gm)
    dx = [ax[i] - mx for i in range(n)]
    dy = [ay[i] - my for i in range(n)]
    dz = [az[i] - mz for i in range(n)]
    dyn_rms = math.sqrt(statistics.fmean(dx[i] ** 2 + dy[i] ** 2 + dz[i] ** 2 for i in range(n)))
    a_par = [dx[i] * eg[0] + dy[i] * eg[1] + dz[i] * eg[2] for i in range(n)]

    rho_v = math.exp(-1.0 / (0.85 * hz))
    dt = 1.0 / hz
    vp = 0.0
    v_par_raw: list[float] = []
    for ap in a_par:
        vp = rho_v * vp + ap * dt
        v_par_raw.append(vp)
    v_drift = _smooth_boxcar(v_par_raw, hz, 4.5)
    v_par = [v_par_raw[i] - v_drift[i] for i in range(n)]

    vars_a = [
        statistics.fmean(v * v for v in dx),
        statistics.fmean(v * v for v in dy),
        statistics.fmean(v * v for v in dz),
    ]
    dom_seq = [ax[:n], ay[:n], az[:n]][max(range(3), key=lambda k: vars_a[k])]

    candidates: dict[str, tuple[list[float], float]] = {
        "a_par": (_smooth_boxcar(a_par, hz, 0.22), 0.06),
        "v_par": (_smooth_boxcar(v_par, hz, 0.22), 0.012),
        "a_dom": (_smooth_boxcar(dom_seq, hz, 0.24), 0.06),
    }

    ang_rom = 0.0
    cgx: list[float] | None = None
    cgy: list[float] | None = None
    cgz: list[float] | None = None
    if has_g and gx_dps is not None and gy_dps is not None and gz_dps is not None:
        gmx = statistics.fmean(gx_dps[:n])
        gmy = statistics.fmean(gy_dps[:n])
        gmz = statistics.fmean(gz_dps[:n])
        cgx = [gx_dps[i] - gmx for i in range(n)]
        cgy = [gy_dps[i] - gmy for i in range(n)]
        cgz = [gz_dps[i] - gmz for i in range(n)]
        vg1, _ = _dominant_pca_axis(cgx, cgy, cgz)
        g_dom = [cgx[i] * vg1[0] + cgy[i] * vg1[1] + cgz[i] * vg1[2] for i in range(n)]
        rho_g = math.exp(-1.0 / (2.0 * hz))
        th = 0.0
        th_raw: list[float] = []
        for gd in g_dom:
            th = rho_g * th + gd * dt
            th_raw.append(th)
        th_drift = _smooth_boxcar(th_raw, hz, 5.0)
        theta_s = _smooth_boxcar([th_raw[i] - th_drift[i] for i in range(n)], hz, 0.20)
        th_sorted = sorted(theta_s)
        ang_rom = _quantile_sorted(th_sorted, 0.95) - _quantile_sorted(th_sorted, 0.05)
        candidates["theta_g"] = (theta_s, 10.0)

    best_name = "v_par"
    best_score = -1e9
    best_acf = 0.0
    best_period = 2.0
    hint = (exercise_hint or "").lower()
    for cname, (sig, min_rom) in candidates.items():
        ss = sorted(sig)
        span = _quantile_sorted(ss, 0.95) - _quantile_sorted(ss, 0.05)
        if span < min_rom:
            continue
        acf_r, per_s = _acf_peak_period(sig, hz, 0.8, 4.2)
        bonus = 0.0
        if hint in ("bicep_curls", "bicep_curl", "tricep_extensions", "tricep_extension", "lateral_shoulder_raises", "lateral_raise"):
            if cname == "theta_g":
                bonus = 0.12
        elif hint in ("dumbbell_shoulder_press", "shoulder_press", "chest_press", "bench_press", "push_press", "bb_military_press"):
            if cname == "v_par":
                bonus = 0.12
        elif hint in ("squats", "squat", "lunges", "lunge", "pushups", "push_up", "situps"):
            if cname in ("v_par", "a_par"):
                bonus = 0.08
        if acf_r + bonus > best_score:
            best_score = acf_r + bonus
            best_acf = acf_r
            best_name = cname
            best_period = per_s if per_s > 0.0 else 2.0

    sig, min_rom = candidates[best_name]
    ss = sorted(sig)
    span = _quantile_sorted(ss, 0.95) - _quantile_sorted(ss, 0.05)
    if span < min_rom:
        return 0, {
            "channel": best_name,
            "reason": "low_rom",
            "is_periodic_set": False,
            "acf": round(best_acf, 3),
            "ibi_cv": 1.0,
            "dyn_rms": round(dyn_rms, 4),
            "ang_rom_deg": round(ang_rom, 1),
        }

    md = min(int(round(1.6 * hz)), max(int(round(0.65 * hz)), int(round(0.58 * best_period * hz))))
    prom = max(0.30 * span, min_rom * 0.65)
    pp = _find_peaks_1d(sig, min_dist=md, min_prom=prom)
    pn = _find_peaks_1d([-v for v in sig], min_dist=md, min_prom=prom)
    p95, p50, p05 = _quantile_sorted(ss, 0.95), _quantile_sorted(ss, 0.50), _quantile_sorted(ss, 0.05)
    if len(pp) >= 2 and len(pn) >= 2 and abs(len(pp) - len(pn)) == 1:
        peaks = pp if len(pp) > len(pn) else pn
    else:
        peaks = pp if (p95 - p50) >= (p50 - p05) else pn

    if len(peaks) >= 3:
        sorted_p = sorted(pr for _, pr in peaks)
        ref = statistics.median(sorted_p[len(sorted_p) // 2 :])
        floor_p = max(min_rom * 0.55, 0.42 * ref)
        peaks = [(i, pr) for i, pr in peaks if pr >= floor_p]

    rep_times = [round(i / hz, 3) for i, _ in peaks]
    cnt = len(rep_times)
    # Alternating curl detection: long cycle (>2.9s) with low gyro duty -> 2x bilateral total reps
    if hint in ("bicep_curl", "bicep_curls") and best_period > 2.9 and has_g and cgx is not None and cgy is not None and cgz is not None:
        active_frac = sum(
            1 for i in range(n) if math.sqrt(cgx[i] ** 2 + cgy[i] ** 2 + cgz[i] ** 2) > 35.0
        ) / n
        if active_frac < 0.75:
            cnt *= 2

    ibi_cv = 1.0
    if len(rep_times) >= 3:
        ibis = [rep_times[k] - rep_times[k - 1] for k in range(1, len(rep_times))]
        mean_ibi = statistics.fmean(ibis)
        if mean_ibi > 1e-6:
            ibi_cv = math.sqrt(statistics.fmean((v - mean_ibi) ** 2 for v in ibis)) / mean_ibi

    is_periodic = (
        cnt >= 4
        and best_acf >= 0.45
        and ibi_cv <= 0.35
        and (dyn_rms >= 0.14 or ang_rom >= 28.0)
    )
    return cnt, {
        "channel": best_name,
        "acf": round(best_acf, 3),
        "period_s": round(best_period, 2),
        "ibi_cv": round(ibi_cv, 3),
        "dyn_rms": round(dyn_rms, 4),
        "ang_rom_deg": round(ang_rom, 1),
        "rep_times": rep_times,
        "is_periodic_set": is_periodic,
    }
