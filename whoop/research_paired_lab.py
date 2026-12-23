"""STRAP Physiological Intelligence Lab V2 — Paired Accuracy Benchmark Library.

Research-only, shadow-mode offline benchmarking toolkit. Never modifies
production physiological algorithms, BLE protocols, persistence, or UI.

Provides:
1. Statistical evaluation primitives (MAE, RMSE, signed bias, median AE, P90 AE,
   Pearson r, Spearman rho, deterministic bootstrap 95% CI, worst-case error,
   coverage accounting, runtime measurement).
2. Clean-room independent implementations of three score-model families evaluated
   on identical qualified sensor windows (zero proprietary weight claims):
   - **STRAP**: production Python formulas (`whoop.health`, `whoop.sleep_analysis`,
     `whoop.research_sleep_performance.leonardseo_sp_c2`, plus the exact lookup
     curve in `ios/Strap/strain_raw_scale_lookup.json`).
   - **wearable5.0** (MIT, `LeonardSEO/wearable5.0@dd60744e`, independent
     re-expression of documented `re/score_formulas.py`): sleep need logistic +
     debt 1/2 or 9/14 capped at 7,668 s, SP-C2, DS-M HR-reserve sigmoid + log
     curve (muscular duration term reported transparently without inventing lifted
     load), and `whoop-formulas` 7/30-night log-HRV logistic recovery proxy.
   - **NOOP** (`ryanbr/noop@07ed67ac` / `2a1de760`, independent re-expression):
     Charge recovery (EWMA robust z-score `1.253 * spread`, logistic `k=1.6,
     z0=-0.20`), SleepDebt (55% carry, 10-min deadband, 14-night cap), and
     Effort strain (Edwards-style %HRR 5-zone log map D=7201 and Banister
     exponential with 0.10 HRR sedentary baseline), rescaled to 0-21 via 21/100.
3. Sleep boundary error vs downstream formula error decomposition.
4. VO2 repeatability, anchor-sensitivity propagation, and uncertainty metrics
   (no invented laboratory CPET values).
5. Healthspan dependence/covariance inflation audit and overlap-leakage check
   with unvalidated age and pace-of-aging outputs explicitly kept unavailable.
"""

from __future__ import annotations

import json
import math
import random
import statistics
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterable, Sequence

# Exact SHA-256-verified lookup resource already committed in STRAP iOS target.
_DEFAULT_STRAIN_LOOKUP_PATH = (
    Path(__file__).resolve().parents[1] / "ios" / "Strap" / "strain_raw_scale_lookup.json"
)
_CACHED_STRAIN_LOOKUP: list[tuple[float, float]] | None = None

# ---------------------------------------------------------------------------
# 1. Statistical evaluation & paired uncertainty primitives
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class PairedStats:
    """Complete summary for a paired (prediction, reference) comparison."""

    name: str
    n_total: int
    n_valid: int
    coverage: float
    mae: float | None
    rmse: float | None
    bias: float | None
    median_ae: float | None
    p90_ae: float | None
    pearson_r: float | None
    spearman_rho: float | None
    mae_ci95: tuple[float, float] | None
    bias_ci95: tuple[float, float] | None
    worst_abs_error: float | None
    worst_signed_error: float | None
    worst_index: int | None
    within_tol_counts: dict[str, int] = field(default_factory=dict)
    missing_reasons: dict[str, int] = field(default_factory=dict)
    runtime_ms: float | None = None
    data_requirements: str = ""

    def to_dict(self) -> dict:
        return {
            "name": self.name,
            "n_total": self.n_total,
            "n_valid": self.n_valid,
            "coverage": round(self.coverage, 4),
            "mae": _r(self.mae),
            "rmse": _r(self.rmse),
            "bias": _r(self.bias),
            "median_ae": _r(self.median_ae),
            "p90_ae": _r(self.p90_ae),
            "pearson_r": _r(self.pearson_r),
            "spearman_rho": _r(self.spearman_rho),
            "mae_ci95": [_r(self.mae_ci95[0]), _r(self.mae_ci95[1])] if self.mae_ci95 else None,
            "bias_ci95": [_r(self.bias_ci95[0]), _r(self.bias_ci95[1])] if self.bias_ci95 else None,
            "worst_abs_error": _r(self.worst_abs_error),
            "worst_signed_error": _r(self.worst_signed_error),
            "worst_index": self.worst_index,
            "within_tol_counts": dict(self.within_tol_counts),
            "missing_reasons": dict(self.missing_reasons),
            "runtime_ms": _r(self.runtime_ms, 3),
            "data_requirements": self.data_requirements,
        }


def _r(value: float | None, digits: int = 4) -> float | None:
    if value is None or not math.isfinite(value):
        return None
    return round(float(value), digits)


def _quantile(sorted_vals: Sequence[float], q: float) -> float:
    n = len(sorted_vals)
    if n == 0:
        raise ValueError("empty sequence")
    if n == 1:
        return float(sorted_vals[0])
    pos = max(0.0, min(1.0, q)) * (n - 1)
    lo = int(math.floor(pos))
    hi = min(n - 1, lo + 1)
    frac = pos - lo
    return float(sorted_vals[lo] + frac * (sorted_vals[hi] - sorted_vals[lo]))


def _ranks(values: Sequence[float]) -> list[float]:
    n = len(values)
    order = sorted(range(n), key=lambda i: values[i])
    ranks = [0.0] * n
    i = 0
    while i < n:
        j = i
        while j + 1 < n and values[order[j + 1]] == values[order[i]]:
            j += 1
        avg_rank = 0.5 * (i + j) + 1.0
        for k in range(i, j + 1):
            ranks[order[k]] = avg_rank
        i = j + 1
    return ranks


def pearson_r(xs: Sequence[float], ys: Sequence[float]) -> float | None:
    n = len(xs)
    if n < 2 or n != len(ys):
        return None
    mx = sum(xs) / n
    my = sum(ys) / n
    xx = sum((x - mx) ** 2 for x in xs)
    yy = sum((y - my) ** 2 for y in ys)
    if xx <= 0 or yy <= 0:
        return None
    cov = sum((x - mx) * (y - my) for x, y in zip(xs, ys))
    return cov / math.sqrt(xx * yy)


def spearman_rho(xs: Sequence[float], ys: Sequence[float]) -> float | None:
    if len(xs) < 2 or len(xs) != len(ys):
        return None
    return pearson_r(_ranks(xs), _ranks(ys))


def bootstrap_ci(
    values: Sequence[float],
    *,
    n_boot: int = 2000,
    seed: int = 20261223,
    alpha: float = 0.05,
) -> tuple[float, float] | None:
    """Deterministic percentile bootstrap CI for the sample mean."""
    n = len(values)
    if n < 2:
        return None
    rng = random.Random(seed)
    vals = [float(v) for v in values]
    means = []
    for _ in range(n_boot):
        s = 0.0
        for _ in range(n):
            s += vals[rng.randrange(n)]
        means.append(s / n)
    means.sort()
    return (_quantile(means, alpha / 2.0), _quantile(means, 1.0 - alpha / 2.0))


def paired_stats(
    name: str,
    predictions: Sequence[float | None],
    references: Sequence[float | None],
    *,
    tolerances: Sequence[float] = (),
    missing_reasons: dict[str, int] | None = None,
    runtime_ms: float | None = None,
    data_requirements: str = "",
    n_boot: int = 2000,
    seed: int = 20261223,
) -> PairedStats:
    """Compute paired error metrics without imputing missing predictions or references."""
    if len(predictions) != len(references):
        raise ValueError("predictions and references must have identical length")
    n_total = len(references)
    pairs: list[tuple[int, float, float]] = []
    reasons = dict(missing_reasons or {})
    for idx, (p, ref) in enumerate(zip(predictions, references)):
        if ref is None or not math.isfinite(ref):
            reasons["missing_reference"] = reasons.get("missing_reference", 0) + 1
            continue
        if p is None or not math.isfinite(p):
            reasons["missing_prediction"] = reasons.get("missing_prediction", 0) + 1
            continue
        pairs.append((idx, float(p), float(ref)))
    n_ref = sum(1 for ref in references if ref is not None and math.isfinite(ref))
    coverage = (len(pairs) / n_ref) if n_ref > 0 else 0.0
    if not pairs:
        return PairedStats(
            name=name,
            n_total=n_total,
            n_valid=0,
            coverage=coverage,
            mae=None,
            rmse=None,
            bias=None,
            median_ae=None,
            p90_ae=None,
            pearson_r=None,
            spearman_rho=None,
            mae_ci95=None,
            bias_ci95=None,
            worst_abs_error=None,
            worst_signed_error=None,
            worst_index=None,
            within_tol_counts={f"<={t:g}": 0 for t in tolerances},
            missing_reasons=reasons,
            runtime_ms=runtime_ms,
            data_requirements=data_requirements,
        )
    signed = [p - r for _, p, r in pairs]
    abs_err = [abs(e) for e in signed]
    abs_sorted = sorted(abs_err)
    worst_pos = max(range(len(pairs)), key=lambda i: abs_err[i])
    preds_v = [p for _, p, _ in pairs]
    refs_v = [r for _, _, r in pairs]
    return PairedStats(
        name=name,
        n_total=n_total,
        n_valid=len(pairs),
        coverage=coverage,
        mae=sum(abs_err) / len(abs_err),
        rmse=math.sqrt(sum(e * e for e in signed) / len(signed)),
        bias=sum(signed) / len(signed),
        median_ae=_quantile(abs_sorted, 0.50),
        p90_ae=_quantile(abs_sorted, 0.90),
        pearson_r=pearson_r(preds_v, refs_v),
        spearman_rho=spearman_rho(preds_v, refs_v),
        mae_ci95=bootstrap_ci(abs_err, n_boot=n_boot, seed=seed),
        bias_ci95=bootstrap_ci(signed, n_boot=n_boot, seed=seed + 1),
        worst_abs_error=abs_err[worst_pos],
        worst_signed_error=signed[worst_pos],
        worst_index=pairs[worst_pos][0],
        within_tol_counts={
            f"<={t:g}": sum(1 for e in abs_err if e <= t + 1e-12) for t in tolerances
        },
        missing_reasons=reasons,
        runtime_ms=runtime_ms,
        data_requirements=data_requirements,
    )


def paired_delta_ci(
    errors_a: Sequence[float],
    errors_b: Sequence[float],
    *,
    n_boot: int = 2000,
    seed: int = 20261223,
) -> dict:
    """Paired bootstrap CI for mean(|e_a| - |e_b|); negative favors A."""
    if len(errors_a) != len(errors_b) or len(errors_a) < 2:
        return {"n": len(errors_a), "mean_diff": None, "ci95": None}
    diffs = [abs(a) - abs(b) for a, b in zip(errors_a, errors_b)]
    ci = bootstrap_ci(diffs, n_boot=n_boot, seed=seed)
    return {
        "n": len(diffs),
        "mean_diff": _r(sum(diffs) / len(diffs)),
        "ci95": [_r(ci[0]), _r(ci[1])] if ci else None,
        "a_wins": sum(1 for d in diffs if d < -1e-12),
        "b_wins": sum(1 for d in diffs if d > 1e-12),
        "ties": sum(1 for d in diffs if abs(d) <= 1e-12),
    }


def binary_epoch_agreement(
    pred_intervals: Sequence[tuple[int, int, str]],
    ref_intervals: Sequence[tuple[int, int, str]],
    *,
    epoch_s: int = 30,
) -> dict:
    """Evaluate binary wake/asleep epoch agreement ONLY on explicitly timestamped overlap.

    Intervals are half-open [start, end) Unix seconds with labels in {"awake", "asleep"}.
    Contradictory or uncovered reference seconds are excluded and counted explicitly.
    Never infers Light/Deep/REM from binary labels.
    """
    if epoch_s <= 0:
        raise ValueError("epoch_s must be positive")
    ref_map: dict[int, set[str]] = {}
    for s, e, lbl in ref_intervals:
        if lbl not in ("awake", "asleep") or e <= s:
            continue
        for t in range(s, e):
            ref_map.setdefault(t, set()).add(lbl)
    pred_map: dict[int, set[str]] = {}
    for s, e, lbl in pred_intervals:
        if lbl not in ("awake", "asleep") or e <= s:
            continue
        for t in range(s, e):
            pred_map.setdefault(t, set()).add(lbl)
    conflicts_ref = sum(1 for v in ref_map.values() if len(v) > 1)
    conflicts_pred = sum(1 for v in pred_map.values() if len(v) > 1)
    clean_ref = {t: next(iter(v)) for t, v in ref_map.items() if len(v) == 1}
    clean_pred = {t: next(iter(v)) for t, v in pred_map.items() if len(v) == 1}
    if not clean_ref:
        return {"common_seconds": 0, "epochs": 0, "reason": "no_timestamped_reference_labels"}
    start = min(clean_ref)
    end = max(clean_ref) + 1
    tp = tn = fp = fn = 0  # positive = asleep
    common_secs = 0
    for ep_start in range(start, end, epoch_s):
        r_sleep = r_wake = p_sleep = p_wake = 0
        for t in range(ep_start, min(end, ep_start + epoch_s)):
            rl = clean_ref.get(t)
            pl = clean_pred.get(t)
            if rl is not None and pl is not None:
                common_secs += 1
                if rl == "asleep":
                    r_sleep += 1
                else:
                    r_wake += 1
                if pl == "asleep":
                    p_sleep += 1
                else:
                    p_wake += 1
        r_tot = r_sleep + r_wake
        if r_tot < epoch_s // 2 or r_sleep == r_wake or p_sleep == p_wake:
            continue
        ry = 1 if r_sleep > r_wake else 0
        py = 1 if p_sleep > p_wake else 0
        if ry == 1 and py == 1:
            tp += 1
        elif ry == 0 and py == 0:
            tn += 1
        elif ry == 0 and py == 1:
            fp += 1
        else:
            fn += 1
    tot = tp + tn + fp + fn
    acc = (tp + tn) / tot if tot else None
    pe = (
        ((tp + fp) * (tp + fn) + (fn + tn) * (fp + tn)) / (tot * tot)
        if tot
        else None
    )
    kappa = ((acc - pe) / (1.0 - pe)) if (acc is not None and pe is not None and pe < 1.0) else None
    sens = tp / (tp + fn) if (tp + fn) else None
    spec = tn / (tn + fp) if (tn + fp) else None
    return {
        "common_seconds": common_secs,
        "ref_seconds": len(clean_ref),
        "ref_coverage": _r(common_secs / len(clean_ref)),
        "ref_conflict_seconds": conflicts_ref,
        "pred_conflict_seconds": conflicts_pred,
        "epochs": tot,
        "tp_asleep": tp,
        "tn_awake": tn,
        "fp_asleep": fp,
        "fn_awake": fn,
        "accuracy": _r(acc),
        "sensitivity_sleep": _r(sens),
        "specificity_wake": _r(spec),
        "cohens_kappa": _r(kappa),
    }


# ---------------------------------------------------------------------------
# 2. STRAP / wearable5.0 / NOOP score candidates (clean-room independent code)
# ---------------------------------------------------------------------------


def load_strain_lookup(path: Path | None = None) -> list[tuple[float, float]]:
    """Load STRAP's exact WhoopDerivedStrain raw-to-score lookup table."""
    global _CACHED_STRAIN_LOOKUP
    if path is None and _CACHED_STRAIN_LOOKUP is not None:
        return _CACHED_STRAIN_LOOKUP
    p = path or _DEFAULT_STRAIN_LOOKUP_PATH
    rows = json.loads(p.read_text(encoding="utf-8"))
    if len(rows) != 211 or rows[0] != [0, 0] or rows[-1] != [0.70195765, 21]:
        raise ValueError("unexpected strain_raw_scale_lookup.json shape")
    table = [(float(a), float(b)) for a, b in rows]
    if path is None:
        _CACHED_STRAIN_LOOKUP = table
    return table


def strap_derived_strain_intensity(hr: float, resting_hr: float, max_hr: float) -> float | None:
    """Mirror of ios/Strap/Analysis/WhoopDerivedStrain.swift intensity."""
    if not (math.isfinite(hr) and math.isfinite(resting_hr) and math.isfinite(max_hr)):
        return None
    if resting_hr <= 0 or max_hr <= resting_hr:
        return None
    reserve = min(1.0, max(0.0, (hr - resting_hr) / (max_hr + 3.0 - resting_hr)))
    if reserve <= 0.30:
        return 0.0
    return 16.0 / (1.0 + math.exp((1.0 - reserve) / 0.15))


def strap_derived_strain_display(raw: float, lookup: list[tuple[float, float]] | None = None) -> float | None:
    """Midpoint lookup matching WhoopDerivedStrain.display(raw:)."""
    table = lookup if lookup is not None else load_strain_lookup()
    if not math.isfinite(raw) or raw < 0 or not table:
        return None
    if raw >= table[-1][0]:
        return 21.0
    lo, hi = 0, len(table) - 1
    while lo < hi:
        mid = (lo + hi) // 2
        if table[mid][0] < raw:
            lo = mid + 1
        else:
            hi = mid
    if lo == 0:
        return table[0][1]
    left, right = table[lo - 1], table[lo]
    return left[1] if raw <= 0.5 * (left[0] + right[0]) else right[1]


def strap_derived_strain_from_seconds(
    second_hr: Sequence[tuple[int, int, bool]],
    resting_hr: float,
    max_hr: float,
) -> float | None:
    """Exact mirror of WhoopDerivedStrain.score on (unix, hr, wearing) tuples."""
    if not (math.isfinite(resting_hr) and math.isfinite(max_hr) and resting_hr > 0 and max_hr > resting_hr):
        return None
    ordered = sorted(second_hr, key=lambda x: x[0])
    unique: list[tuple[int, int, bool]] = []
    for row in ordered:
        if not unique or unique[-1][0] != row[0]:
            unique.append(row)
    if not unique:
        return None
    total = 0.0
    for i in range(max(0, len(unique) - 1)):
        t0, h0, w0 = unique[i]
        t1, h1, w1 = unique[i + 1]
        if not (w0 and w1 and 35 <= h0 <= 220 and 35 <= h1 <= 220):
            continue
        wt = strap_derived_strain_intensity(float(h0), resting_hr, max_hr)
        if wt is None:
            continue
        dt = min(3, max(0, t1 - t0))
        total += wt * float(dt) / 691200.0
    return strap_derived_strain_display(total)


# --- wearable5.0 (MIT, LeonardSEO/wearable5.0@dd60744e) independent mirrors ---

W5_DEBT_CAP_MIN = 7_668_000 / 60_000.0  # 127.8 min
W5_STRAIN_NEED_MAX_MIN = 6_120_000 / 60_000.0  # 102.0 min
W5_DAY_STRAIN_GATE = 0.323484997


def w5_strain_need_min(prior_day_strain: float) -> float | None:
    """wearable5.0 SN-PE logistic: 102 / (1 + exp((17 - s) / 3.5)) minutes."""
    if not math.isfinite(prior_day_strain) or prior_day_strain < 0:
        return None
    return W5_STRAIN_NEED_MAX_MIN / (1.0 + math.exp(max(-50.0, min(50.0, (17.0 - prior_day_strain) / 3.5))))


def w5_debt_next_min(
    prev_need_min: float,
    prev_asleep_min: float,
    prev_sleep_perf: float | None,
    main_sleep_count: int,
) -> float:
    """wearable5.0 debt rule: 1/2 or 9/14 of (need - asleep), capped at 127.8 min."""
    f = (9.0 / 14.0) if (main_sleep_count >= 7 and prev_sleep_perf is not None and prev_sleep_perf >= 77.0) else 0.5
    return max(0.0, min(W5_DEBT_CAP_MIN, f * (prev_need_min - prev_asleep_min)))


def w5_sleep_need_min(
    base_need_min: float,
    debt_min: float,
    prior_day_strain: float | None,
    nap_asleep_min: float = 0.0,
) -> float | None:
    """wearable5.0 additive sleep need = base + debt + strain_need - nap."""
    if not (math.isfinite(base_need_min) and base_need_min > 0 and math.isfinite(debt_min)):
        return None
    sn = w5_strain_need_min(prior_day_strain) if prior_day_strain is not None else 0.0
    if sn is None:
        return None
    return max(60.0, base_need_min + max(0.0, debt_min) + sn - max(0.0, nap_asleep_min))


def w5_sp_c2(asleep_min: float, need_min: float, consistency_pct: float | None) -> float | None:
    """wearable5.0 SP-C2 sleep performance (0-100)."""
    if not (math.isfinite(asleep_min) and math.isfinite(need_min) and need_min > 0):
        return None
    if asleep_min <= 0:
        return 0.0
    ratio = asleep_min / need_min
    if not (0.25 <= ratio <= 1.5):
        return None
    c = 80.0 if (consistency_pct is None or consistency_pct == 0.0) else consistency_pct
    if not (math.isfinite(c) and 0.0 <= c <= 100.0):
        return None
    v = 94.81929 - 4.67893 * (ratio ** -2.88390) + 0.23588 * (c - 80.0)
    return max(0.0, min(100.0, v)) if math.isfinite(v) else None


def w5_recovery_whoop_formulas(
    earlier_hrv_ms: Sequence[float],
    hrv_ms: float | None,
    sleep_perf: float | None,
    consistency_pct: float | None,
) -> float | None:
    """wearable5.0 `recovery` (from MIT majcheradam/whoop-formulas structure)."""
    if hrv_ms is None or sleep_perf is None or not (math.isfinite(hrv_ms) and hrv_ms > 0 and math.isfinite(sleep_perf)):
        return None
    past = [math.log(h) for h in earlier_hrv_ms if h is not None and math.isfinite(h) and h > 0][-30:]
    if len(past) < 2:
        return None
    week = math.log(hrv_ms) - statistics.median(past[-7:])
    month = math.log(hrv_ms) - statistics.median(past)
    spread = max(statistics.stdev(past), 1e-3)
    q = (sleep_perf - 75.0) / 10.0
    c = 80.0 if (consistency_pct is None or consistency_pct == 0.0) else consistency_pct
    z = (
        0.630701
        + 2.959245 * week
        + 5.13287 * (week ** 2)
        + 3.871758 * (month ** 2)
        + 0.512569 * month / spread
        - 1.217057 * max(month - week, 0.0)
        - 0.62106 * math.log(spread / 0.15)
        + 0.196624 * q
        + 0.197666 * min(q + 1.0, 0.0)
        - 0.119744 * (c - 60.0) / 20.0
    )
    return 100.0 / (1.0 + math.exp(max(-50.0, min(50.0, -z))))


def w5_day_strain_from_seconds(
    second_hr: Sequence[tuple[int, int, bool]],
    resting_hr: float,
    max_hr: float,
    *,
    muscular_minutes: Sequence[float] = (),
    gate: float = W5_DAY_STRAIN_GATE,
) -> float | None:
    """wearable5.0 DS-M day strain on 1-Hz worn samples (1/60 min weight per second)."""
    if not (math.isfinite(resting_hr) and math.isfinite(max_hr) and resting_hr > 0 and max_hr > resting_hr):
        return None
    by_min: dict[int, list[int]] = {}
    for t, h, w in second_hr:
        if w and 35 <= h <= 220:
            by_min.setdefault(t // 60, []).append(h)
    if not by_min:
        return None
    load = 0.0
    denom = max_hr - resting_hr
    for hrs in by_min.values():
        mean_hr = sum(hrs) / len(hrs)
        r = max(-0.29, min(1.1, (mean_hr - resting_hr) / denom))
        exponent = max(-50.0, min(50.0, (gate - r) / 0.015))
        load += math.exp(5.991151 * (r - 0.5)) / (1.0 + math.exp(exponent))
    muscle = sum(max(0.0, m - 12.0) for m in muscular_minutes)
    return max(0.0, min(21.0, 3.756623 + 8.531223 * math.log1p(0.010644 * (load + 2.13351306 * muscle))))


# --- NOOP (ryanbr/noop@07ed67ac / 2a1de760) independent mirrors ---

NOOP_W_HRV = 0.55
NOOP_W_RHR = 0.20
NOOP_W_SLEEP = 0.15
NOOP_W_RESP = 0.05
NOOP_W_SKIN_TEMP = 0.05
NOOP_LOGISTIC_K = 1.6
NOOP_LOGISTIC_Z0 = -0.20
NOOP_SLEEP_PERF_CENTER = 0.85
NOOP_SLEEP_PERF_SCALE = 0.12
NOOP_DEBT_CARRY = 0.55
NOOP_DEBT_MIN_MIN = 10.0
NOOP_DEBT_WINDOW = 14


def noop_sleep_debt_min(recent_asleep_min: Sequence[float], base_need_min: float = 480.0) -> float:
    """NOOP SleepDebt recurrence: next = 0.55 * max(0, need + debt - slept), <10 min -> 0."""
    debt = 0.0
    usable = [m for m in recent_asleep_min if m is not None and math.isfinite(m) and m > 0]
    for slept in usable[-NOOP_DEBT_WINDOW:]:
        calc = NOOP_DEBT_CARRY * max(0.0, base_need_min + debt - slept)
        debt = 0.0 if calc < NOOP_DEBT_MIN_MIN else calc
    return round(debt, 1)


def noop_ewma_baseline(values: Sequence[float], *, alpha: float = 0.15, min_nights: int = 7) -> tuple[float, float] | None:
    """Robust EWMA baseline + abs-deviation spread proxy (mirrors NOOP Baselines concept)."""
    clean = [float(v) for v in values if v is not None and math.isfinite(v)]
    if len(clean) < min_nights:
        return None
    mu = clean[0]
    spread = max(1e-3, statistics.pstdev(clean[:min_nights]) / 1.253)
    for v in clean[1:]:
        err = abs(v - mu)
        mu = alpha * v + (1.0 - alpha) * mu
        spread = alpha * err + (1.0 - alpha) * spread
    return (mu, max(spread, 1e-3))


def noop_charge_recovery(
    hrv_ms: float | None,
    rhr_bpm: float | None,
    hrv_baseline: tuple[float, float] | None,
    rhr_baseline: tuple[float, float] | None,
    *,
    resp_rpm: float | None = None,
    resp_baseline: tuple[float, float] | None = None,
    sleep_perf_pct: float | None = None,
    skin_temp_dev_c: float | None = None,
) -> float | None:
    """NOOP RecoveryScorer.recovery (Charge) scaled 0-100."""
    if hrv_ms is None or hrv_baseline is None or not (math.isfinite(hrv_ms) and hrv_ms > 0):
        return None

    def z(val: float, mu: float, spread: float) -> float:
        return (val - mu) / max(1.253 * spread, 1e-9)

    terms: list[tuple[float, float]] = [(z(hrv_ms, hrv_baseline[0], hrv_baseline[1]), NOOP_W_HRV)]
    if rhr_bpm is not None and math.isfinite(rhr_bpm) and rhr_baseline is not None:
        terms.append((z(rhr_baseline[0], rhr_bpm, rhr_baseline[1]), NOOP_W_RHR))
    if resp_rpm is not None and math.isfinite(resp_rpm) and resp_baseline is not None:
        terms.append((z(resp_baseline[0], resp_rpm, resp_baseline[1]), NOOP_W_RESP))
    if sleep_perf_pct is not None and math.isfinite(sleep_perf_pct):
        sp = max(0.0, min(1.0, sleep_perf_pct / 100.0))
        terms.append(((sp - NOOP_SLEEP_PERF_CENTER) / NOOP_SLEEP_PERF_SCALE, NOOP_W_SLEEP))
    if skin_temp_dev_c is not None and math.isfinite(skin_temp_dev_c):
        terms.append((-abs(skin_temp_dev_c) / 1.0, NOOP_W_SKIN_TEMP))
    total_w = sum(w for _, w in terms)
    comp_z = sum(zv * w for zv, w in terms) / total_w
    raw = 100.0 / (1.0 + math.exp(max(-50.0, min(50.0, -NOOP_LOGISTIC_K * (comp_z - NOOP_LOGISTIC_Z0)))))
    return max(0.0, min(100.0, raw))


def noop_effort_strain_from_seconds(
    second_hr: Sequence[tuple[int, int, bool]],
    resting_hr: float,
    max_hr: float,
    *,
    method: str = "edwards",
    female: bool = False,
) -> float | None:
    """NOOP StrainScorer.strain rescaled to WHOOP 0-21 via 21/100."""
    if not (math.isfinite(resting_hr) and math.isfinite(max_hr) and resting_hr > 0 and max_hr > resting_hr):
        return None
    ordered = sorted((t, h) for t, h, w in second_hr if w and 35 <= h <= 220)
    unique: list[tuple[int, int]] = []
    for t, h in ordered:
        if not unique or unique[-1][0] != t:
            unique.append((t, h))
    if len(unique) < 20:
        return None
    hrr = max_hr - resting_hr
    scale, b = (0.86, 1.67) if female else (0.64, 1.92)
    sed_hrr = 0.10
    sed_rate = scale * sed_hrr * math.exp(b * sed_hrr)
    trimp = 0.0
    for i in range(len(unique)):
        t, h = unique[i]
        dt_s = min(30, max(1, unique[i + 1][0] - t)) if i + 1 < len(unique) else 1
        dt_min = dt_s / 60.0
        x = max(0.0, min(1.0, (h - resting_hr) / hrr))
        if method == "edwards":
            pct = x * 100.0
            wt = 5 if pct >= 90 else 4 if pct >= 80 else 3 if pct >= 70 else 2 if pct >= 60 else 1 if pct >= 50 else 0
            trimp += wt * dt_min
        elif method == "banister":
            gross = x * scale * math.exp(b * x)
            trimp += dt_min * max(0.0, gross - sed_rate)
        else:
            raise ValueError(f"unknown method: {method}")
    if method == "edwards":
        denom = 7201.0
    else:
        ceil = 24.0 * 60.0 * scale * math.exp(b)
        denom = ceil - sed_rate * 24.0 * 60.0 + 1.0
    effort_100 = max(0.0, min(100.0, 100.0 * math.log1p(trimp) / math.log(denom)))
    return effort_100 * (21.0 / 100.0)


def strap_banister_strain_from_seconds(
    second_hr: Sequence[tuple[int, int, bool]],
    resting_hr: float,
    max_hr: float,
    *,
    female: bool = False,
) -> float | None:
    """STRAP `whoop.health.strain_score` (Banister TRIMP, 21*(1-exp(-trimp/150)))."""
    if not (math.isfinite(resting_hr) and math.isfinite(max_hr) and resting_hr > 0 and max_hr > resting_hr):
        return None
    ordered = sorted((t, h) for t, h, w in second_hr if w and 35 <= h <= 220)
    unique: list[tuple[int, int]] = []
    for t, h in ordered:
        if not unique or unique[-1][0] != t:
            unique.append((t, h))
    if len(unique) < 2:
        return None
    scale, b = (0.86, 1.67) if female else (0.64, 1.92)
    hrr = max_hr - resting_hr
    trimp = 0.0
    for i in range(len(unique) - 1):
        t0, h0 = unique[i]
        t1, _ = unique[i + 1]
        dt_min = min(3, max(0, t1 - t0)) / 60.0
        x = max(0.0, min(1.0, (h0 - resting_hr) / hrr))
        trimp += dt_min * x * scale * math.exp(b * x)
    return 21.0 * (1.0 - math.exp(-trimp / 150.0))


# ---------------------------------------------------------------------------
# 3. Sleep boundary vs downstream formula error decomposition
# ---------------------------------------------------------------------------


def decompose_boundary_vs_formula(
    *,
    detected_asleep_min: Sequence[float | None],
    oracle_asleep_min: Sequence[float | None],
    need_min: Sequence[float | None],
    consistency_pct: Sequence[float | None],
    ref_perf: Sequence[float | None],
    perf_fn=w5_sp_c2,
) -> dict:
    """Separate error caused by wrong sleep duration/boundary from formula error.

    - `total_err`: perf(detected_asleep, need, cons) - ref_perf
    - `formula_err`: perf(oracle_asleep, need, cons) - ref_perf
    - `boundary_propagated_err`: perf(detected_asleep, need, cons) - perf(oracle_asleep, need, cons)
    Invariant: total_err == formula_err + boundary_propagated_err on every valid night.
    """
    n = len(ref_perf)
    if not (len(detected_asleep_min) == len(oracle_asleep_min) == len(need_min) == len(consistency_pct) == n):
        raise ValueError("all sequences must have equal length")
    det_preds: list[float | None] = []
    ora_preds: list[float | None] = []
    prop_errs: list[float | None] = []
    for da, oa, nd, c, rp in zip(detected_asleep_min, oracle_asleep_min, need_min, consistency_pct, ref_perf):
        pd = perf_fn(da, nd, c) if (da is not None and nd is not None) else None
        po = perf_fn(oa, nd, c) if (oa is not None and nd is not None) else None
        det_preds.append(pd)
        ora_preds.append(po)
        prop_errs.append((pd - po) if (pd is not None and po is not None and rp is not None) else None)
    s_total = paired_stats("end_to_end_detected_boundary", det_preds, ref_perf, tolerances=(2.0, 5.0))
    s_formula = paired_stats("formula_only_oracle_boundary", ora_preds, ref_perf, tolerances=(2.0, 5.0))
    s_prop = paired_stats("boundary_propagated_delta", prop_errs, [0.0 if x is not None else None for x in prop_errs], tolerances=(2.0, 5.0))
    paired_idx = [
        i for i in range(n)
        if det_preds[i] is not None and ora_preds[i] is not None and ref_perf[i] is not None
    ]
    abs_total_sum = sum(abs(det_preds[i] - ref_perf[i]) for i in paired_idx)
    abs_form_sum = sum(abs(ora_preds[i] - ref_perf[i]) for i in paired_idx)
    abs_prop_sum = sum(abs(det_preds[i] - ora_preds[i]) for i in paired_idx)
    # Variance share on exact paired subset
    var_form = statistics.pvariance([ora_preds[i] - ref_perf[i] for i in paired_idx]) if len(paired_idx) >= 2 else None
    var_prop = statistics.pvariance([det_preds[i] - ora_preds[i] for i in paired_idx]) if len(paired_idx) >= 2 else None
    var_tot = statistics.pvariance([det_preds[i] - ref_perf[i] for i in paired_idx]) if len(paired_idx) >= 2 else None
    return {
        "n_paired": len(paired_idx),
        "end_to_end": s_total.to_dict(),
        "formula_only": s_formula.to_dict(),
        "boundary_propagated": s_prop.to_dict(),
        "abs_error_ratio_formula_to_total": _r(abs_form_sum / abs_total_sum) if abs_total_sum > 0 else None,
        "abs_error_ratio_boundary_to_total": _r(abs_prop_sum / abs_total_sum) if abs_total_sum > 0 else None,
        "error_variance_formula": _r(var_form),
        "error_variance_boundary": _r(var_prop),
        "error_variance_total": _r(var_tot),
    }


# ---------------------------------------------------------------------------
# 4. VO2 repeatability & uncertainty propagation (zero invented lab values)
# ---------------------------------------------------------------------------


def acsm_hrr_running_vo2(
    speed_mps: float,
    mean_hr: float,
    resting_hr: float,
    max_hr: float,
    duration_s: float,
    grade: float = 0.0,
) -> float | None:
    """Exact mirror of Swift `Hrv.runningVO2Estimate`."""
    vals = (speed_mps, mean_hr, resting_hr, max_hr, duration_s, grade)
    if not all(math.isfinite(v) for v in vals):
        return None
    if not (2.0 <= speed_mps <= 5.5 and duration_s >= 360 and abs(grade) <= 0.02):
        return None
    if not (35 <= resting_hr <= 100 and 140 <= max_hr <= 220 and max_hr > resting_hr + 40):
        return None
    if not (resting_hr < mean_hr < max_hr):
        return None
    reserve = (mean_hr - resting_hr) / (max_hr - resting_hr)
    if not (0.65 <= reserve <= 0.90):
        return None
    speed_m_per_min = speed_mps * 60.0
    vo2_cost = 0.2 * speed_m_per_min + 0.9 * speed_m_per_min * grade + 3.5
    est = (vo2_cost - 3.5) / reserve + 3.5
    return est if (math.isfinite(est) and 20.0 <= est <= 85.0) else None


def uth_passive_vo2(max_hr: float, resting_hr: float) -> float | None:
    """Exact mirror of Swift `Hrv.vo2Max` (Uth et al. 2004): 15.3 * HRmax / HRrest."""
    if not (math.isfinite(max_hr) and math.isfinite(resting_hr) and resting_hr > 0 and max_hr > resting_hr):
        return None
    v = 15.3 * max_hr / resting_hr
    return v if (math.isfinite(v) and 15.0 <= v <= 95.0) else None


def vo2_anchor_uncertainty(
    *,
    resting_hr: float,
    max_hr: float,
    rhr_sd_bpm: float,
    hrmax_sd_bpm: float,
    speed_mps: float | None = None,
    mean_hr: float | None = None,
    hr_sd_bpm: float = 0.0,
) -> dict:
    """First-order delta-method uncertainty propagation (ml/kg/min) for Uth & ACSM-HRR.

    Reports analytical sensitivity to RHR/HRmax anchor error — never fabricates lab truth.
    """
    uth = uth_passive_vo2(max_hr, resting_hr)
    out: dict = {"lab_reference_available": False, "uth_ml_kg_min": _r(uth)}
    if uth is not None:
        d_uth_drhr = -15.3 * max_hr / (resting_hr * resting_hr)
        d_uth_dmax = 15.3 / resting_hr
        var_uth = (d_uth_drhr * rhr_sd_bpm) ** 2 + (d_uth_dmax * hrmax_sd_bpm) ** 2
        out["uth_sd_propagated"] = _r(math.sqrt(var_uth))
        out["uth_sdc95"] = _r(1.96 * math.sqrt(2.0 * var_uth))
        out["uth_sens_per_1bpm_rhr"] = _r(d_uth_drhr)
        out["uth_sens_per_1bpm_hrmax"] = _r(d_uth_dmax)
    if speed_mps is not None and mean_hr is not None:
        gps = acsm_hrr_running_vo2(speed_mps, mean_hr, resting_hr, max_hr, 600.0, 0.0)
        out["acsm_hrr_ml_kg_min"] = _r(gps)
        if gps is not None:
            eps = 0.5
            g_r = acsm_hrr_running_vo2(speed_mps, mean_hr, resting_hr + eps, max_hr, 600.0, 0.0)
            g_m = acsm_hrr_running_vo2(speed_mps, mean_hr, resting_hr, max_hr + eps, 600.0, 0.0)
            g_h = acsm_hrr_running_vo2(speed_mps, mean_hr + eps, resting_hr, max_hr, 600.0, 0.0)
            dr = (g_r - gps) / eps if g_r is not None else None
            dm = (g_m - gps) / eps if g_m is not None else None
            dh = (g_h - gps) / eps if g_h is not None else None
            if dr is not None and dm is not None and dh is not None:
                var_g = (dr * rhr_sd_bpm) ** 2 + (dm * hrmax_sd_bpm) ** 2 + (dh * hr_sd_bpm) ** 2
                out["acsm_sd_propagated"] = _r(math.sqrt(var_g))
                out["acsm_sdc95"] = _r(1.96 * math.sqrt(2.0 * var_g))
                out["acsm_sens_per_1bpm_rhr"] = _r(dr)
                out["acsm_sens_per_1bpm_hrmax"] = _r(dm)
    return out


def repeatability_summary(values: Sequence[float]) -> dict:
    """Within-subject repeatability stats on repeated observations (same method)."""
    clean = [float(v) for v in values if v is not None and math.isfinite(v)]
    n = len(clean)
    if n < 2:
        return {"n": n, "mean": _r(clean[0]) if n == 1 else None, "sd": None, "cv_pct": None, "sdc95": None}
    mu = sum(clean) / n
    sd = statistics.stdev(clean)
    ci = bootstrap_ci(clean, seed=20261223)
    return {
        "n": n,
        "mean": _r(mu),
        "sd": _r(sd),
        "cv_pct": _r(100.0 * sd / abs(mu)) if mu != 0 else None,
        "sdc95": _r(1.96 * math.sqrt(2.0) * sd),
        "min": _r(min(clean)),
        "max": _r(max(clean)),
        "mean_ci95": [_r(ci[0]), _r(ci[1])] if ci else None,
    }


# ---------------------------------------------------------------------------
# 5. Healthspan dependence / covariance & longitudinal leakage audit
# ---------------------------------------------------------------------------

HEALTHSPAN_CONTRIBUTORS = (
    "sleep_duration",
    "sleep_consistency",
    "steps",
    "hr_zones_1_3",
    "hr_zones_4_5",
    "strength_activity",
    "vo2_max",
    "resting_heart_rate",
    "lean_body_mass",
)


def healthspan_dependence_audit(
    series_by_contributor: dict[str, Sequence[float | None]],
    *,
    window_long_days: int = 180,
    window_short_days: int = 30,
) -> dict:
    """Quantify empirical contributor correlations, VIF (multicollinearity),
    effective independent contributor count (Galwey/Li-Ji eigenvalue proxy),
    and 30d-vs-180d window overlap leakage.

    NEVER outputs an unvalidated biological age or Pace of Aging score.
    """
    present = []
    coverage = {}
    max_len = max((len(v) for v in series_by_contributor.values()), default=0)
    for k in HEALTHSPAN_CONTRIBUTORS:
        vals = series_by_contributor.get(k, [])
        n_obs = sum(1 for x in vals if x is not None and math.isfinite(x))
        coverage[k] = {
            "observed_days": n_obs,
            "fraction_of_span": _r(n_obs / max_len) if max_len > 0 else 0.0,
            "meets_180d_gate": n_obs >= window_long_days,
            "curve_validated": False,
        }
        if n_obs >= 10:
            present.append(k)

    # Pairwise Pearson correlation matrix on complete pairwise observations.
    corr: dict[str, dict[str, float | None]] = {}
    n_pairs_min: int | None = None
    for a in present:
        corr[a] = {}
        va = series_by_contributor[a]
        for b in present:
            vb = series_by_contributor[b]
            pairs = [
                (float(x), float(y))
                for x, y in zip(va, vb)
                if x is not None and y is not None and math.isfinite(x) and math.isfinite(y)
            ]
            if len(pairs) >= 10:
                n_pairs_min = len(pairs) if n_pairs_min is None else min(n_pairs_min, len(pairs))
                corr[a][b] = _r(pearson_r([p[0] for p in pairs], [p[1] for p in pairs]))
            else:
                corr[a][b] = None

    # Variance inflation factor (VIF) and effective independent dimension on complete-case matrix.
    complete_rows = []
    for i in range(max_len):
        row = [series_by_contributor[k][i] if i < len(series_by_contributor[k]) else None for k in present]
        if all(x is not None and math.isfinite(x) for x in row):
            complete_rows.append([float(x) for x in row])

    eff_dim = None
    vif: dict[str, float | None] = {}
    variance_inflation_ratio = None
    if len(complete_rows) >= max(15, len(present) + 5) and len(present) >= 2:
        # Normalize the complete-case columns to unit Euclidean norm. This
        # gives the same Pearson correlation matrix as sample-standardization,
        # without a third-party dependency in protocol CI.
        keep_idx = []
        columns = []
        for i, column in enumerate(zip(*complete_rows)):
            mean = statistics.mean(column)
            centered = [x - mean for x in column]
            norm = math.hypot(*centered)
            if norm / math.sqrt(len(complete_rows) - 1) > 1e-12 and math.isfinite(norm):
                keep_idx.append(i)
                columns.append([x / norm for x in centered])

        k = len(columns)
        if k >= 2:
            R = [[0.0] * k for _ in range(k)]
            for i in range(k):
                R[i][i] = 1.0
                for j in range(i):
                    r = math.fsum(a * b for a, b in zip(columns[i], columns[j]))
                    R[i][j] = R[j][i] = max(-1.0, min(1.0, r))

            # For a symmetric correlation matrix, sum(lambda) = trace(R) = k
            # and sum(lambda**2) = sum(R_ij**2). No eigensolver is needed.
            eff_dim = k * k / math.fsum(r * r for row in R for r in row)
            variance_inflation_ratio = math.fsum(abs(r) for row in R for r in row) / k

            # The original 1e-6 ridge makes R positive definite even with
            # perfectly collinear contributors. Cholesky R+ridge = L L^T;
            # diag(inv(R+ridge))_i = ||L^-1 e_i||^2.
            L = [[0.0] * k for _ in range(k)]
            for i in range(k):
                for j in range(i + 1):
                    residual = R[i][j] - math.fsum(L[i][m] * L[j][m] for m in range(j))
                    L[i][j] = math.sqrt(residual + 1e-6) if i == j else residual / L[j][j]
            for pos, orig_i in enumerate(keep_idx):
                y = [0.0] * k
                for i in range(pos, k):
                    rhs = float(i == pos) - math.fsum(L[i][j] * y[j] for j in range(pos, i))
                    y[i] = rhs / L[i][i]
                vif[present[orig_i]] = _r(math.fsum(v * v for v in y), 3)

    overlap_days = min(window_short_days, window_long_days)
    return {
        "contributors_total": len(HEALTHSPAN_CONTRIBUTORS),
        "contributors_with_data": len(present),
        "missing_contributors": [k for k in HEALTHSPAN_CONTRIBUTORS if k not in present],
        "span_days": max_len,
        "complete_case_days": len(complete_rows),
        "coverage": coverage,
        "pairwise_correlations": corr,
        "effective_independent_contributors": _r(eff_dim, 3),
        "naive_additive_variance_inflation_ratio": _r(variance_inflation_ratio, 3),
        "vif": vif,
        "window_overlap_fraction_30d_in_180d": _r(overlap_days / window_long_days),
        "age_output_available": False,
        "pace_of_aging_available": False,
        "reason": "unvalidated_curves_missing_covariance_and_longitudinal_reference",
    }
