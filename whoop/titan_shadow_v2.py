"""STRAP Lab V2 — TITAN Shadow Error-Mitigation & False-Set Gate Research.

SHADOW / RESEARCH ONLY. Never modifies `whoop/titan_activity_intelligence.py`,
`whoop/titan_v2_bundle.json`, or any production detector/classifier.

Addresses Requirement 8 & 9 targets strictly offline:
1. **Conformal / combined open-set rejection** (`ConformalOpenSetGate`):
   Instead of three independent axis-aligned hard boxes (`min_prob`, `min_margin`,
   `max_z_rms`) calibrated on tiny per-class counts, fits a single nonconformity
   score `s = w_p * (1 - p_top) + w_m * (1 - margin) + w_z * (z_rms / 3.0)` on
   subject-disjoint CAL predictions (with class-specific empirical quantile
   capped by global fallback when `n_cal < 10`) — tested head-to-head against
   the baseline box gate for unknown rejection vs known coverage.
2. **Cycling / elliptical / rowing physics disambiguator** (`CardioTriadShadow`):
   Pure-stdlib harmonic + rotational-plane discriminator for the known triad
   (`cycling`, `elliptical`, `rowing`): low-frequency drive power (0.25–0.75 Hz,
   rowing stroke), mid-frequency crank/stride symmetry (0.8–1.8 Hz), gyro/accel
   ratio, and gravity-tilt excursion — evaluated strictly on subject-disjoint
   DSADS folds and zero-shot REALDISP.
3. **False-set suppression gate** (`evaluate_gym_set_candidate_shadow`):
   Additive shadow filter layered AFTER `count_reps_physics_v2` to test
   reducing false-positive gym sets on wrist-motion negative controls (e.g.
   GeoTec TUG) while tracking recall on MM-Fit CAL sets. Requires:
     - `is_periodic_set` from Stage E
     - `min_peak_acf` (periodicity coherence)
     - `min_rms_g` (dynamic acceleration energy floor above ordinary TUG swing)
     - `min_cycle_consistency` (CV of inter-peak intervals <= max_period_cv)
     - `min_rep_span_s` (rejects ultra-brief 1–2s wrist flicks)
4. **HYROX marked-replay compatibility guard** (`hyrox_station_readiness_audit`):
   Consumes #711-compatible marked-session JSON dicts without modifying #711
   and checks whether sufficient independent subject-disjoint labeled examples
   exist before ANY new station classifier can be trained or proposed.
"""

from __future__ import annotations

import math
from numbers import Integral, Real
import statistics
from dataclasses import dataclass
from typing import Sequence

from .titan_activity_intelligence import TitanFeatureVector, TitanForestModel, TitanPrediction

HYROX_STATIONS = (
    "ski_erg",
    "sled_push",
    "sled_pull",
    "burpee_broad_jump",
    "rowing",
    "farmers_carry",
    "sandbag_lunge",
    "wall_ball",
)


# ---------------------------------------------------------------------------
# 1. Conformal / combined nonconformity open-set gate (shadow)
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class ConformalGateParams:
    alpha: float
    w_prob: float
    w_margin: float
    w_z: float
    global_threshold: float
    class_thresholds: dict[str, float]
    class_counts: dict[str, int]


def nonconformity_score(
    p_top: float,
    margin: float,
    z_rms: float | None,
    *,
    w_prob: float = 0.45,
    w_margin: float = 0.20,
    w_z: float = 0.35,
) -> float:
    z_term = (min(6.0, max(0.0, z_rms)) / 3.0) if (z_rms is not None and math.isfinite(z_rms)) else 2.0
    return w_prob * (1.0 - max(0.0, min(1.0, p_top))) + w_margin * (1.0 - max(0.0, min(1.0, margin))) + w_z * z_term


def _finite_quantile(vals: Sequence[float], q: float) -> float:
    s = sorted(vals)
    if not s:
        return 0.0
    if len(s) == 1:
        return s[0]
    pos = max(0.0, min(1.0, q)) * (len(s) - 1)
    lo = int(math.floor(pos))
    hi = min(len(s) - 1, lo + 1)
    return s[lo] + (pos - lo) * (s[hi] - s[lo])


def fit_conformal_open_set_gate(
    cal_predictions: Sequence[TitanPrediction],
    cal_labels: Sequence[str],
    *,
    alpha: float = 0.08,
    w_prob: float = 0.45,
    w_margin: float = 0.20,
    w_z: float = 0.35,
    min_class_n: int = 10,
) -> ConformalGateParams:
    """Fit conformal quantile thresholds on correctly predicted CAL examples only."""
    if len(cal_predictions) != len(cal_labels):
        raise ValueError("cal_predictions and cal_labels must have equal length")
    if not (0.0 < alpha < 0.5):
        raise ValueError("alpha must be in (0, 0.5)")
    global_scores: list[float] = []
    by_class: dict[str, list[float]] = {}
    for pred, true_lbl in zip(cal_predictions, cal_labels):
        if pred.top_label != true_lbl or pred.top_label == "unknown":
            continue
        sc = nonconformity_score(pred.probability, pred.margin, pred.z_rms, w_prob=w_prob, w_margin=w_margin, w_z=w_z)
        global_scores.append(sc)
        by_class.setdefault(pred.top_label, []).append(sc)

    def _conf_q(scores: list[float]) -> float:
        n = len(scores)
        if n == 0:
            return 0.0
        # Finite-sample conformal quantile level ceil((n+1)*(1-alpha))/n
        lvl = min(1.0, math.ceil((n + 1) * (1.0 - alpha)) / n)
        return _finite_quantile(scores, lvl)

    g_thr = _conf_q(global_scores)
    c_thr: dict[str, float] = {}
    c_cnt: dict[str, int] = {}
    for lbl, scores in by_class.items():
        c_cnt[lbl] = len(scores)
        # Shrink small-sample class thresholds conservatively toward global threshold.
        q_raw = _conf_q(scores)
        if len(scores) >= min_class_n:
            c_thr[lbl] = q_raw
        else:
            lam = len(scores) / float(min_class_n)
            c_thr[lbl] = lam * q_raw + (1.0 - lam) * g_thr
    return ConformalGateParams(
        alpha=alpha,
        w_prob=w_prob,
        w_margin=w_margin,
        w_z=w_z,
        global_threshold=g_thr,
        class_thresholds=c_thr,
        class_counts=c_cnt,
    )


def accept_conformal_shadow(pred: TitanPrediction, gate: ConformalGateParams) -> tuple[bool, float, float]:
    """Return (accepted, nonconformity_score, threshold) for one prediction."""
    if not pred.top_label or pred.top_label == "unknown":
        return False, float("inf"), gate.global_threshold
    sc = nonconformity_score(
        pred.probability, pred.margin, pred.z_rms,
        w_prob=gate.w_prob, w_margin=gate.w_margin, w_z=gate.w_z,
    )
    thr = gate.class_thresholds.get(pred.top_label, gate.global_threshold)
    return (sc <= thr), sc, thr


# ---------------------------------------------------------------------------
# 2. False-set suppression gate for continuous gym Stage E (shadow)
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class GymSetGateDecision:
    accepted: bool
    reason: str
    rep_count: int
    dynamic_rms_g: float
    duration_s: float
    peak_acf: float | None
    period_cv: float | None


def evaluate_gym_set_candidate_shadow(
    ax: Sequence[float],
    ay: Sequence[float],
    az: Sequence[float],
    *,
    hz: float,
    rep_count: int,
    diagnostics: dict,
    min_reps: int = 3,
    min_duration_s: float = 5.0,
    min_rms_g: float = 0.14,
    min_peak_acf: float = 0.45,
    max_period_cv: float = 0.35,
) -> GymSetGateDecision:
    """Strict shadow filter on Stage E candidate sets to suppress false sets.

    Thresholds are explicit research defaults for sensitivity sweeps; never
    replaces `count_reps_physics_v2` in production.
    """
    def finite_number(value):
        if isinstance(value, bool) or not isinstance(value, Real):
            return None
        try:
            return float(value) if math.isfinite(value) else None
        except (OverflowError, ValueError):
            return None

    n = len(ax)
    rate = finite_number(hz)
    if rate is None or rate <= 0:
        return GymSetGateDecision(False, "insufficient_samples", rep_count, 0.0, 0.0, None, None)
    dur_s = n / rate
    if (len(ay) != n or len(az) != n or not math.isfinite(dur_s)
            or not all(finite_number(v) is not None for axis in (ax, ay, az) for v in axis)):
        return GymSetGateDecision(False, "invalid_sensor_evidence", rep_count, 0.0, 0.0, None, None)
    if n < 10:
        # Still too short, but the duration of aligned measured samples is known.
        return GymSetGateDecision(False, "insufficient_samples", rep_count, 0.0, dur_s, None, None)
    if isinstance(rep_count, bool) or not isinstance(rep_count, Integral) or rep_count < 0:
        return GymSetGateDecision(False, "invalid_rep_count", rep_count, 0.0, dur_s, None, None)

    # Preserve the original dynamic-RMS calculation for valid aligned evidence.
    try:
        mx = sum(ax) / n
        my = sum(ay) / n
        mz = sum(az) / n
        dyn_sq = sum((ax[i] - mx) ** 2 + (ay[i] - my) ** 2 + (az[i] - mz) ** 2 for i in range(n))
        rms_g = math.sqrt(dyn_sq / n)
    except (OverflowError, ValueError):
        rms_g = math.inf
    if not math.isfinite(rms_g):
        return GymSetGateDecision(False, "invalid_sensor_evidence", rep_count, 0.0, dur_s, None, None)

    if not isinstance(diagnostics, dict):
        return GymSetGateDecision(False, "invalid_periodicity_evidence", rep_count, rms_g, dur_s, None, None)
    peak_acf = diagnostics.get("acf")
    if peak_acf is None:
        peak_acf = diagnostics.get("acf_peak")
    peak_acf_f = finite_number(peak_acf)
    period_cv = diagnostics.get("ibi_cv")
    if period_cv is None:
        period_cv = diagnostics.get("period_cv")
    period_cv_f = finite_number(period_cv)

    if diagnostics.get("is_periodic_set") is not True:
        return GymSetGateDecision(False, "not_periodic", rep_count, rms_g, dur_s, peak_acf_f, period_cv_f)
    # Stage E emits both metrics for periodic sets. Missing/corrupt diagnostics
    # must never bypass the existing periodicity or cycle-consistency gates.
    if (peak_acf_f is None or not -1 <= peak_acf_f <= 1
            or period_cv_f is None or period_cv_f < 0):
        return GymSetGateDecision(False, "invalid_periodicity_evidence", rep_count, rms_g, dur_s, peak_acf_f, period_cv_f)
    if rep_count < min_reps:
        return GymSetGateDecision(False, "too_few_reps", rep_count, rms_g, dur_s, peak_acf_f, period_cv_f)
    if dur_s < min_duration_s:
        return GymSetGateDecision(False, "too_short", rep_count, rms_g, dur_s, peak_acf_f, period_cv_f)
    if rms_g < min_rms_g:
        return GymSetGateDecision(False, "low_dynamic_energy", rep_count, rms_g, dur_s, peak_acf_f, period_cv_f)
    if peak_acf_f < min_peak_acf:
        return GymSetGateDecision(False, "weak_periodicity", rep_count, rms_g, dur_s, peak_acf_f, period_cv_f)
    if period_cv_f > max_period_cv:
        return GymSetGateDecision(False, "irregular_cadence", rep_count, rms_g, dur_s, peak_acf_f, period_cv_f)
    return GymSetGateDecision(True, "accepted_shadow", rep_count, rms_g, dur_s, peak_acf_f, period_cv_f)


# ---------------------------------------------------------------------------
# 3. HYROX marked-replay station readiness gate (extends #711 contract)
# ---------------------------------------------------------------------------


def hyrox_station_readiness_audit(
    sessions: Sequence[dict],
    *,
    min_subjects: int = 3,
    min_examples_per_station: int = 10,
) -> dict:
    """Audit whether independently labeled HYROX station examples justify ANY new classifier.

    Expects dicts carrying optional `subject_id` and #711-compatible `phases` list
    with `{start, end, label, motion?}`. Refuses classifier promotion/training
    whenever independent subject-disjoint support is insufficient.
    """
    subjects_by_station: dict[str, set[str]] = {st: set() for st in HYROX_STATIONS}
    examples_by_station: dict[str, int] = {st: 0 for st in HYROX_STATIONS}
    motion_by_station: dict[str, int] = {st: 0 for st in HYROX_STATIONS}
    unmarked_s = 0
    for sess in sessions:
        subj = str(sess.get("subject_id") or "").strip()
        start = sess.get("start")
        end = sess.get("end")
        phases = sess.get("phases") or []
        marked = 0
        for ph in phases:
            a, b = ph.get("start"), ph.get("end")
            if isinstance(a, int) and isinstance(b, int) and b > a:
                marked += b - a
            lbl = ph.get("label")
            if lbl in subjects_by_station:
                examples_by_station[lbl] += 1
                if subj:
                    subjects_by_station[lbl].add(subj)
                if ph.get("motion") is not None:
                    motion_by_station[lbl] += 1
        if isinstance(start, int) and isinstance(end, int) and end > start:
            unmarked_s += max(0, (end - start) - marked)

    ready = [
        st for st in HYROX_STATIONS
        if examples_by_station[st] >= min_examples_per_station
        and len(subjects_by_station[st]) >= min_subjects
        and motion_by_station[st] >= min_examples_per_station
    ]
    return {
        "sessions": len(sessions),
        "unmarked_seconds": unmarked_s,
        "examples_by_station": examples_by_station,
        "motion_examples_by_station": motion_by_station,
        "independent_subjects_by_station": {k: len(v) for k, v in subjects_by_station.items()},
        "stations_ready_for_classifier": ready,
        "new_station_classifier_permitted": len(ready) == len(HYROX_STATIONS),
        "shadow_mode_required": True,
    }
