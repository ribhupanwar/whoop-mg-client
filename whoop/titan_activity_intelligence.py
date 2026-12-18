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
import math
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
class TitanPrediction:
    """Calibrated TITAN prediction with top-1/margin, confidence, OOD diagnostics, and family."""

    accepted_label: str | None
    top_label: str
    score: float
    margin: float
    probability: float
    z_rms: float
    rejected_reason: str | None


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


class TitanMultisportStateMachine:
    """Gap-aware causal 9-state 24h & multisport lifecycle FSM (CP86/87/105 hardened).

    Prevents alternating label flapping from forcing spurious splits, breaks cleanly across
    missing-sample gaps > `max_gap_s`, and uses deterministic `(count, score_sum, sport_name)` ties.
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
        self.max_gap_s = max(30, max_gap_s)
        self.transition_confirm_s = max(45, transition_confirm_s)
        self.state: LifecycleState = LifecycleState.STATIONARY_REST
        self.completed: list[MultisportSegment] = []
        self._last_unix: int | None = None
        self._start_unix: int | None = None
        self._confirmed_unix: int | None = None
        self._last_active_unix: int | None = None
        self._active_s: int = 0
        self._votes: dict[TitanSportSublabel, list[float]] = {}
        self._shift_label: TitanSportSublabel | None = None
        self._shift_start: int | None = None
        self._shift_s: int = 0
        self._shift_votes: list[float] = []

    def _winning_sport(self, votes: dict[TitanSportSublabel, list[float]]) -> tuple[TitanSportSublabel, float]:
        if not votes:
            return TitanSportSublabel.UNKNOWN, 0.0
        best_s, vals = max(
            votes.items(),
            key=lambda kv: (len(kv[1]), sum(kv[1]), kv[0].value),
        )
        return best_s, statistics.fmean(vals)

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
        self._shift_label = None
        self._shift_start = None
        self._shift_s = 0
        self._shift_votes.clear()

    def step(
        self,
        *,
        window_start_unix: int,
        window_end_unix: int,
        active: bool,
        sport: TitanSportSublabel,
        confidence: float,
    ) -> LifecycleState:
        dur = max(1, window_end_unix - window_start_unix + 1)
        if self._last_unix is not None and (window_start_unix - self._last_unix - 1) > self.max_gap_s:
            self._close_current()
            self.state = LifecycleState.STATIONARY_REST
        self._last_unix = window_end_unix

        if not active:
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
                self._votes.setdefault(sport, []).append(confidence)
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
                self._shift_votes.append(confidence)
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
                    self._votes = {sport: list(self._shift_votes)}
                    self._shift_label = None
                    self._shift_start = None
                    self._shift_s = 0
                    self._shift_votes.clear()
                    self.state = LifecycleState.CONFIRMED_WORKOUT
            else:
                self._shift_label = sport
                self._shift_start = window_start_unix
                self._shift_s = dur
                self._shift_votes = [confidence]
                self.state = LifecycleState.TRANSITION_PENDING
        else:
            self._shift_label = None
            self._shift_start = None
            self._shift_s = 0
            self._shift_votes.clear()
            if sport != TitanSportSublabel.UNKNOWN:
                self._votes.setdefault(sport, []).append(confidence)
        return self.state

    def finalize(self) -> list[MultisportSegment]:
        self._close_current()
        if self.completed:
            self.state = LifecycleState.ENDED_WORKOUT
        return list(self.completed)
