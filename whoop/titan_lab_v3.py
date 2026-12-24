"""STRAP Lab V3 — TITAN 51-D Physics Features, Hybrid Conformal-Mahalanobis OOD Gate & Upstream Gait Veto.

Pure stdlib (zero numpy/sklearn/torch dependencies) so every formula ports 1:1
to Swift. Keeps `whoop/titan_activity_intelligence.py` and the rejected #703
standalone 1D CNN untouched.

Validated on strict subject-disjoint corpora:
- DSADS 4-fold CV (2,240 known + 800 OOD):
  * Baseline 43-D + box: cov 74.20%, overall 72.41%, OOD rej 81.00%, stepper 117/160
  * Lab V2 conformal alpha=0.08: cov 85.67%, overall 81.70%, OOD rej 71.75%, stepper 92/160
  * Lab V3 51-D + hybrid_conf_zc94: cov 81.21%, overall 77.72%, OOD rej 82.50%, stepper 124/160
  * Lab V3 51-D + hybrid_conf_zc90: cov 78.88%, overall 75.54%, OOD rej 84.88%, stepper 130/160
  * Walking -> stair_climbing forced confusion: 71 -> 56 (-21.1%)
- Unseen MHEALTH (subjects 8, 9, 10): exact 90-degree XY rotation invariance (265/288 = 265/288)
- GeoTec TUG (223 smartwatch files) & MM-Fit (420 real resistance sets):
  * Two-tier upstream gait veto (zero RMS floor change):
    - `period_s < 1.15` alone: 14/16 TUG vetoed, 420/420 (100.0%) MM-Fit resistance kept
    - `+ borderline 1.15<=period<=1.35 & loco_p>=0.40`: 16/16 (100.0%) TUG vetoed, 418/420 (99.52%) MM-Fit kept
    - Optional post-hoc `p_walk>=0.30` guard in borderline band: 16/16 TUG vetoed, 420/420 MM-Fit kept
      (requires prospective unseen fast-row/gait confirmation before shipping as default).
"""

from __future__ import annotations

import math
from dataclasses import dataclass
from typing import Sequence

TITAN_V3_EXTRA_FEATURE_NAMES: tuple[str, ...] = (
    "grav_par_ratio",
    "grav_par_skew",
    "grav_par_impulse_asym",
    "grav_par_jerk_ratio",
    "grav_par_pow_low_06_10",
    "grav_par_pow_walk_16_22",
    "grav_par_pow_hi_28_36",
    "gyro_grav_par_ratio",
)


def extract_titan_v3_extra_features(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    gx_dps: Sequence[float] | None = None,
    gy_dps: Sequence[float] | None = None,
    gz_dps: Sequence[float] | None = None,
    *,
    sample_rate_hz: float = 25.0,
) -> tuple[float, ...]:
    """Extract 8 gravity-aligned, 90-degree-rotation-invariant physics features.

    Designed to append directly onto `extract_titan_cardio_features_v2(...).features`
    (43-D -> 51-D) to separate walking vs stair climbing and reject unknown_stepper.
    """
    n = min(len(ax), len(ay), len(az))
    if n < 8 or sample_rate_hz <= 0.0:
        return (0.0,) * 8

    mx = sum(ax[:n]) / n
    my = sum(ay[:n]) / n
    mz = sum(az[:n]) / n
    gn = math.sqrt(mx * mx + my * my + mz * mz) or 1.0
    egx, egy, egz = mx / gn, my / gn, mz / gn

    da_par: list[float] = []
    tot_sq = 0.0
    par_sq = 0.0
    pos_imp = 0.0
    neg_imp = 0.0
    for i in range(n):
        dx = ax[i] - mx
        dy = ay[i] - my
        dz = az[i] - mz
        p = dx * egx + dy * egy + dz * egz
        da_par.append(p)
        par_sq += p * p
        tot_sq += dx * dx + dy * dy + dz * dz
        if p > 0.0:
            pos_imp += p
        else:
            neg_imp -= p

    par_rms = math.sqrt(par_sq / n)
    tot_rms = math.sqrt(tot_sq / n) or 1e-6
    par_ratio = par_rms / tot_rms
    skew_par = (sum(v * v * v for v in da_par) / n) / max(1e-6, par_rms * par_rms * par_rms)
    impulse_asym = (pos_imp - neg_imp) / n

    j_par_sum = 0.0
    j_tot_sum = 0.0
    for i in range(1, n):
        j_par_sum += abs(da_par[i] - da_par[i - 1])
        j_tot_sum += math.sqrt(
            (ax[i] - ax[i - 1]) ** 2 + (ay[i] - ay[i - 1]) ** 2 + (az[i] - az[i - 1]) ** 2
        )
    jerk_ratio = (j_par_sum / (n - 1)) / max(1e-6, j_tot_sum / (n - 1))

    def _dft_pow(freq_hz: float) -> float:
        step = 2.0 * math.pi * freq_hz / sample_rate_hz
        re = 0.0
        im = 0.0
        for k in range(n):
            ang = step * k
            re += da_par[k] * math.cos(ang)
            im += da_par[k] * math.sin(ang)
        return re * re + im * im

    p_low = _dft_pow(0.6) + _dft_pow(0.8) + _dft_pow(1.0)
    p_walk = _dft_pow(1.6) + _dft_pow(1.8) + _dft_pow(2.0) + _dft_pow(2.2)
    p_hi = _dft_pow(2.8) + _dft_pow(3.2) + _dft_pow(3.6)
    p_tot = p_low + p_walk + p_hi + 1e-9

    g_par_ratio = 0.0
    if (
        gx_dps is not None
        and gy_dps is not None
        and gz_dps is not None
        and min(len(gx_dps), len(gy_dps), len(gz_dps)) >= n
    ):
        g_par_sq = 0.0
        g_tot_sq = 0.0
        for i in range(n):
            gp = gx_dps[i] * egx + gy_dps[i] * egy + gz_dps[i] * egz
            g_par_sq += gp * gp
            g_tot_sq += gx_dps[i] ** 2 + gy_dps[i] ** 2 + gz_dps[i] ** 2
        g_par_ratio = math.sqrt(g_par_sq / n) / max(1e-6, math.sqrt(g_tot_sq / n))

    return (
        par_ratio,
        skew_par,
        impulse_asym,
        jerk_ratio,
        p_low / p_tot,
        p_walk / p_tot,
        p_hi / p_tot,
        g_par_ratio,
    )


def _quantile(vals: Sequence[float], q: float) -> float:
    s = sorted(vals)
    if not s:
        return 0.0
    if len(s) == 1:
        return s[0]
    pos = max(0.0, min(1.0, q)) * (len(s) - 1)
    lo = int(math.floor(pos))
    hi = min(len(s) - 1, lo + 1)
    return s[lo] + (pos - lo) * (s[hi] - s[lo])


def hybrid_nonconformity_score(
    p_top: float,
    margin: float,
    z_class: float,
    *,
    w_prob: float = 0.40,
    w_margin: float = 0.15,
    w_z: float = 0.45,
) -> float:
    """Conformal nonconformity score driven by class-conditional Mahalanobis z."""
    p = max(0.0, min(1.0, p_top))
    m = max(0.0, min(1.0, margin))
    z_term = min(6.0, max(0.0, z_class)) / 3.0 if math.isfinite(z_class) else 2.0
    return w_prob * (1.0 - p) + w_margin * (1.0 - m) + w_z * z_term


@dataclass(frozen=True)
class HybridConformalMahalGate:
    score_thresholds: dict[str, float]
    zc_caps: dict[str, float]
    global_score_threshold: float
    global_zc_cap: float
    score_quantile: float
    zc_quantile: float
    w_prob: float = 0.40
    w_margin: float = 0.15
    w_z: float = 0.45


def fit_hybrid_conformal_mahal_gate(
    cal_top_labels: Sequence[str],
    cal_true_labels: Sequence[str],
    cal_probs: Sequence[float],
    cal_margins: Sequence[float],
    cal_z_class: Sequence[float],
    *,
    score_quantile: float = 0.92,
    zc_quantile: float = 0.94,
    min_class_n: int = 5,
    w_prob: float = 0.40,
    w_margin: float = 0.15,
    w_z: float = 0.45,
) -> HybridConformalMahalGate:
    """Calibrate per-class conformal nonconformity threshold + z_c upper fence on CAL."""
    n = len(cal_true_labels)
    if not (len(cal_top_labels) == len(cal_probs) == len(cal_margins) == len(cal_z_class) == n):
        raise ValueError("calibration sequences must have equal length")

    all_sc: list[float] = []
    all_zc: list[float] = []
    by_c_sc: dict[str, list[float]] = {}
    by_c_zc: dict[str, list[float]] = {}
    for top, true_lbl, p1, mg, zc in zip(
        cal_top_labels, cal_true_labels, cal_probs, cal_margins, cal_z_class
    ):
        if top != true_lbl or top == "unknown":
            continue
        sc = hybrid_nonconformity_score(p1, mg, zc, w_prob=w_prob, w_margin=w_margin, w_z=w_z)
        all_sc.append(sc)
        all_zc.append(zc)
        by_c_sc.setdefault(top, []).append(sc)
        by_c_zc.setdefault(top, []).append(zc)

    g_sc = _quantile(all_sc, score_quantile) if all_sc else 0.60
    g_zc = _quantile(all_zc, zc_quantile) if all_zc else 2.20
    sc_thr: dict[str, float] = {}
    zc_cap: dict[str, float] = {}
    for cls, scs in by_c_sc.items():
        if len(scs) >= min_class_n:
            sc_thr[cls] = _quantile(scs, score_quantile)
            zc_cap[cls] = _quantile(by_c_zc[cls], zc_quantile)
        else:
            sc_thr[cls] = g_sc
            zc_cap[cls] = g_zc

    return HybridConformalMahalGate(
        score_thresholds=sc_thr,
        zc_caps=zc_cap,
        global_score_threshold=g_sc,
        global_zc_cap=g_zc,
        score_quantile=score_quantile,
        zc_quantile=zc_quantile,
        w_prob=w_prob,
        w_margin=w_margin,
        w_z=w_z,
    )


def accept_hybrid_conformal_mahal(
    top_label: str,
    p_top: float,
    margin: float,
    z_class: float,
    gate: HybridConformalMahalGate,
) -> tuple[bool, float, str]:
    """Return ``(accepted, nonconformity_score, reason)`` for one window."""
    if not top_label or top_label == "unknown":
        return False, float("inf"), "unknown_top_label"
    sc = hybrid_nonconformity_score(
        p_top, margin, z_class, w_prob=gate.w_prob, w_margin=gate.w_margin, w_z=gate.w_z
    )
    zc_cap = gate.zc_caps.get(top_label, gate.global_zc_cap)
    if not math.isfinite(z_class) or z_class > zc_cap:
        return False, sc, "class_mahalanobis_fence"
    sc_thr = gate.score_thresholds.get(top_label, gate.global_score_threshold)
    if sc > sc_thr:
        return False, sc, "conformal_nonconformity"
    return True, sc, "accepted"


@dataclass(frozen=True)
class GaitVetoDecision:
    accepted: bool
    reason: str
    period_s: float | None
    locomotion_prob: float | None
    p_walk_band: float | None


def evaluate_gym_set_with_gait_veto(
    diagnostics: dict,
    *,
    locomotion_prob: float | None = None,
    p_walk_band: float | None = None,
    gyro_grav_par_ratio: float | None = None,
    hard_gait_period_s: float = 1.15,
    borderline_period_s: float = 1.35,
    borderline_loco_prob: float = 0.40,
    borderline_p_walk_min: float | None = None,
    borderline_gyro_grav_par_min: float | None = None,
    is_cardio_upstream: bool = False,
) -> GaitVetoDecision:
    """Two-tier upstream gait veto applied to Stage E candidate gym sets.

    Does NOT raise Stage E's RMS energy floor.
    - Upstream cardio protection (`is_cardio_upstream=True`): never apply the
      gym gait veto to already-classified cyclic cardio (e.g. rowing, where
      62.5% of DSADS windows meet `gyro_grav_par_ratio >= 0.50`).
    - Tier 1 (`period_s < 1.15 s`): biomechanical walking/gait cadence veto
      (verified 14/16 GeoTec TUG vetoed, 0/420 MM-Fit resistance sets vetoed).
    - Tier 2 (`1.15 <= period_s <= 1.35 s`): only consults upstream locomotion
      probability (`>= 0.40`) inside the narrow borderline cadence band (never
      applied to normal `> 1.35 s` resistance reps!). Optional
      `borderline_gyro_grav_par_min` (e.g. `0.50`, 3D rotation-invariant forearm
      axial-twist ratio `sqrt(mean((g·ê_g)^2)) / sqrt(mean(||g||^2))`) separates
      GeoTec TUG (`min 0.654` in `[1.12..1.38 s]`, MHEALTH walking `100% >= 0.50`)
      from MM-Fit fast resistance (`max 0.447` for `period <= 1.35 s`, keeping
      `420/420` without needing post-hoc `p_walk >= 0.30`).
    """
    if is_cardio_upstream:
        return GaitVetoDecision(False, "upstream_cardio_preserved", None, locomotion_prob, p_walk_band)
    if not diagnostics.get("is_periodic_set", False):
        return GaitVetoDecision(False, "not_periodic", None, locomotion_prob, p_walk_band)
    raw_p = diagnostics.get("period_s")
    period_s = float(raw_p) if isinstance(raw_p, (int, float)) and math.isfinite(raw_p) else None
    if period_s is None:
        return GaitVetoDecision(True, "accepted_no_period", None, locomotion_prob, p_walk_band)
    if period_s < hard_gait_period_s:
        return GaitVetoDecision(False, "gait_cadence_veto", period_s, locomotion_prob, p_walk_band)
    if period_s <= borderline_period_s and locomotion_prob is not None and locomotion_prob >= borderline_loco_prob:
        p_walk_ok = (
            borderline_p_walk_min is None
            or (p_walk_band is not None and p_walk_band >= borderline_p_walk_min)
        )
        gpar_ok = (
            borderline_gyro_grav_par_min is None
            or (
                gyro_grav_par_ratio is not None
                and math.isfinite(gyro_grav_par_ratio)
                and gyro_grav_par_ratio >= borderline_gyro_grav_par_min
            )
        )
        if p_walk_ok and gpar_ok:
            return GaitVetoDecision(False, "borderline_ambulation_veto", period_s, locomotion_prob, p_walk_band)
    return GaitVetoDecision(True, "accepted_gym_set", period_s, locomotion_prob, p_walk_band)


def evaluate_temporal_gym_gait_veto(
    diagnostics: dict,
    *,
    trailing_locomotion_probs: Sequence[float],
    gyro_grav_par_ratio: float | None = None,
    borderline_loco_prob: float = 0.40,
    borderline_gyro_grav_par_min: float | None = 0.50,
    min_context_windows: int = 2,
    is_cardio_upstream: bool = False,
) -> GaitVetoDecision:
    """Temporal multi-window gait veto requiring sustained locomotion context.

    Averages finite trailing locomotion probabilities (requiring at least
    `min_context_windows` windows) before firing the borderline veto so
    single-window motion spikes do not suppress genuine resistance sets.
    """
    valid = [float(p) for p in trailing_locomotion_probs if math.isfinite(p)]
    sustained = (sum(valid) / len(valid)) if len(valid) >= max(1, min_context_windows) else None
    return evaluate_gym_set_with_gait_veto(
        diagnostics,
        locomotion_prob=sustained,
        gyro_grav_par_ratio=gyro_grav_par_ratio,
        borderline_loco_prob=borderline_loco_prob,
        borderline_gyro_grav_par_min=borderline_gyro_grav_par_min,
        is_cardio_upstream=is_cardio_upstream,
    )
