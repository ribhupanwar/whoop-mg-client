"""Lightweight 1D CNN Shadow Classifier for STRAP TITAN Activity Research.

Clean-room, independently designed shadow candidate exploring whether a compact
depthwise-separable 1D CNN over orientation-aware 6-axis IMU windows (with optional
late-fusion scalar context for HR/cadence/R22/quality/wear state) improves upon
the existing TITAN hierarchical multi-prototype classifier on frozen subject-disjoint
validation splits.

Safety & Governance:
- Strictly shadow/research only; production `titan_activity_intelligence.py` remains
  the baseline and is NOT replaced or modified.
- Zero proprietary weights or external model downloads.
- No fabricated HR/R18/R22 features: absent optional modalities are explicitly masked.
- Does NOT touch BLE, sync, ACK/trim, or any protected physiological algorithms.
- Pure Python stdlib for all preprocessing, calibration, temporal aggregation,
  complexity accounting, and evaluation metrics (`torch` is imported lazily inside
  `build_torch_cnn`). Passes zero-dependency `unittest` discovery on any CI runner.
"""

from __future__ import annotations

from dataclasses import dataclass
import math
from typing import Sequence


CLASS_DEFAULT_UNKNOWN = "unknown"


@dataclass(frozen=True)
class WindowContext:
    """Optional auxiliary scalars (explicitly masked when unavailable; never fabricated)."""

    hr_norm: float = 0.0
    has_hr: float = 0.0
    cadence_norm: float = 0.0
    has_cadence: float = 0.0
    r22_energy_norm: float = 0.0
    has_r22: float = 0.0
    signal_quality: float = 1.0
    on_wrist: float = 1.0

    def as_list(self) -> list[float]:
        return [
            float(self.hr_norm) if self.has_hr > 0.5 else 0.0,
            1.0 if self.has_hr > 0.5 else 0.0,
            float(self.cadence_norm) if self.has_cadence > 0.5 else 0.0,
            1.0 if self.has_cadence > 0.5 else 0.0,
            float(self.r22_energy_norm) if self.has_r22 > 0.5 else 0.0,
            1.0 if self.has_r22 > 0.5 else 0.0,
            float(self.signal_quality),
            float(self.on_wrist),
        ]


def build_orientation_aware_tensor(
    axes_6: Sequence[Sequence[float]],
    *,
    gyro_scale: float = 180.0,
) -> list[list[float]]:
    """Convert a 6xT window [ax, ay, az (g), gx, gy, gz (deg/s)] into a 9xT tensor.

    Channels:
      0..2: raw accel [ax, ay, az] in g
      3:    gravity-parallel dynamic accel (orientation-invariant)
      4:    gravity-perpendicular dynamic accel magnitude (orientation-invariant)
      5:    total dynamic accel magnitude (orientation-invariant)
      6..8: scaled gyro [gx, gy, gz] / gyro_scale
    """
    if len(axes_6) != 6:
        raise ValueError(f"Expected 6 axes, got {len(axes_6)}")
    t = len(axes_6[0])
    if t < 4 or any(len(row) != t for row in axes_6):
        raise ValueError("Expected shape (6, T>=4) with uniform axis lengths")
    for row in axes_6:
        for v in row:
            if not math.isfinite(float(v)):
                raise ValueError("Input IMU window contains non-finite values")

    ax, ay, az = [list(map(float, axes_6[i])) for i in range(3)]
    scale = max(1e-6, float(gyro_scale))
    gx, gy, gz = [[float(v) / scale for v in axes_6[i]] for i in range(3, 6)]

    mx = sum(ax) / t
    my = sum(ay) / t
    mz = sum(az) / t
    gm = math.sqrt(mx * mx + my * my + mz * mz)
    if gm > 1e-6:
        egx, egy, egz = mx / gm, my / gm, mz / gm
    else:
        egx, egy, egz = 0.0, 0.0, 1.0

    a_par: list[float] = []
    a_perp: list[float] = []
    a_mag: list[float] = []
    for i in range(t):
        dx, dy, dz = ax[i] - mx, ay[i] - my, az[i] - mz
        p = dx * egx + dy * egy + dz * egz
        sq = dx * dx + dy * dy + dz * dz
        a_par.append(p)
        a_mag.append(math.sqrt(max(0.0, sq)))
        a_perp.append(math.sqrt(max(0.0, sq - p * p)))

    return [ax, ay, az, a_par, a_perp, a_mag, gx, gy, gz]


def softmax_row(logits: Sequence[float], temperature: float = 1.0) -> list[float]:
    """Numerically stable temperature-scaled softmax over a 1D logit vector."""
    if not logits:
        return []
    t = max(1e-3, float(temperature))
    scaled = [float(v) / t for v in logits]
    m = max(scaled)
    exps = [math.exp(v - m) for v in scaled]
    s = sum(exps)
    return [v / s for v in exps] if s > 0.0 else [1.0 / len(exps)] * len(exps)


def fit_temperature_scaling(cal_logits: Sequence[Sequence[float]], cal_targets: Sequence[int]) -> float:
    """Fit scalar temperature T > 0 by minimizing NLL strictly on calibration data."""
    n = len(cal_logits)
    if n == 0 or n != len(cal_targets):
        return 1.0
    best_t = 1.0
    best_nll = float("inf")
    log_lo, log_hi = math.log(0.25), math.log(6.0)
    steps = 60
    for s in range(steps):
        t = math.exp(log_lo + (log_hi - log_lo) * (s / (steps - 1)))
        nll = 0.0
        for row, target in zip(cal_logits, cal_targets):
            probs = softmax_row(row, t)
            p_true = max(1e-12, min(1.0, probs[int(target)]))
            nll -= math.log(p_true)
        nll /= n
        if nll < best_nll:
            best_nll = nll
            best_t = t
    return best_t


def _quantile(values: Sequence[float], q: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(float(v) for v in values)
    pos = max(0.0, min(1.0, float(q))) * (len(ordered) - 1)
    lo = int(math.floor(pos))
    hi = min(len(ordered) - 1, lo + 1)
    frac = pos - lo
    return ordered[lo] * (1.0 - frac) + ordered[hi] * frac


def fit_open_set_threshold(
    cal_probs: Sequence[Sequence[float]],
    cal_targets: Sequence[int],
    *,
    target_accept_rate: float = 0.90,
) -> float:
    """Fit max-probability rejection threshold strictly from calibration subjects."""
    if not cal_probs or len(cal_probs) != len(cal_targets):
        return 0.0
    max_all: list[float] = []
    max_correct: list[float] = []
    for row, target in zip(cal_probs, cal_targets):
        best_idx = max(range(len(row)), key=lambda i: row[i])
        best_p = float(row[best_idx])
        max_all.append(best_p)
        if best_idx == int(target):
            max_correct.append(best_p)
    pool = max_correct if max_correct else max_all
    q = max(0.0, min(1.0, 1.0 - float(target_accept_rate)))
    return _quantile(pool, q)


def top_k_predictions(
    probs: Sequence[float],
    labels: Sequence[str],
    k: int = 3,
) -> list[tuple[str, float]]:
    """Return top-k (label, calibrated_probability) pairs sorted descending."""
    pairs = sorted(zip(labels, (float(p) for p in probs)), key=lambda kv: kv[1], reverse=True)
    return pairs[: max(1, k)]


def aggregate_temporal_probabilities(
    window_probs: Sequence[Sequence[float]],
    *,
    alpha: float = 0.65,
) -> list[list[float]]:
    """Causal exponential moving average aggregation over sequential segment probabilities."""
    if not window_probs:
        return []
    a = max(0.0, min(1.0, float(alpha)))
    ema = [float(v) for v in window_probs[0]]
    out: list[list[float]] = [list(ema)]
    for row in window_probs[1:]:
        ema = [a * float(c) + (1.0 - a) * e for c, e in zip(row, ema)]
        s = sum(ema)
        out.append([v / s for v in ema] if s > 1e-12 else list(ema))
    return out


def estimate_cnn_macs(seq_len: int = 100, in_channels: int = 9, num_classes: int = 8) -> dict[str, int]:
    """Analytic parameter & MAC count for the compact depthwise-separable 1D CNN."""
    l1 = seq_len
    mac_c1 = l1 * 24 * in_channels * 7
    p_c1 = 24 * in_channels * 7 + 24

    l2 = seq_len // 2
    mac_dw = l2 * 24 * 5
    p_dw = 24 * 5 + 24
    mac_pw = l2 * 32 * 24
    p_pw = 32 * 24 + 32

    l3 = l2 // 2
    mac_c3 = l3 * 48 * 32 * 3
    p_c3 = 48 * 32 * 3 + 48

    mac_fc = 96 * num_classes
    p_fc = 96 * num_classes + num_classes

    total_macs = mac_c1 + mac_dw + mac_pw + mac_c3 + mac_fc
    total_params = p_c1 + p_dw + p_pw + p_c3 + p_fc
    return {
        "params": total_params,
        "macs_per_window": total_macs,
        "fp32_weight_bytes": total_params * 4,
        "int8_weight_bytes_est": total_params,
    }


def apply_user_correction_overlay(
    base_probs: Sequence[float],
    labels: Sequence[str],
    confirmed_label: str | None,
    *,
    boost: float = 0.0,
) -> list[float]:
    """Apply bounded, reversible personalization prior ONLY for user-confirmed labels."""
    out = [float(v) for v in base_probs]
    if confirmed_label is None or boost <= 0.0 or confirmed_label not in labels:
        return out
    idx = labels.index(confirmed_label)
    out[idx] += float(min(0.25, boost))
    s = sum(out)
    return [v / s for v in out] if s > 1e-12 else out


def build_torch_cnn(num_classes: int, in_channels: int = 9, use_context: bool = False):
    """Build the compact PyTorch 1D CNN (lazy import so stdlib CI stays dependency-free)."""
    import torch
    import torch.nn as nn

    class TitanShadowCNN1D(nn.Module):
        def __init__(self) -> None:
            super().__init__()
            self.block1 = nn.Sequential(
                nn.Conv1d(in_channels, 24, kernel_size=7, padding=3, bias=False),
                nn.BatchNorm1d(24),
                nn.ReLU(inplace=True),
                nn.MaxPool1d(2),
            )
            self.block2 = nn.Sequential(
                nn.Conv1d(24, 24, kernel_size=5, padding=2, groups=24, bias=False),
                nn.Conv1d(24, 32, kernel_size=1, bias=False),
                nn.BatchNorm1d(32),
                nn.ReLU(inplace=True),
                nn.MaxPool1d(2),
            )
            self.block3 = nn.Sequential(
                nn.Conv1d(32, 48, kernel_size=3, padding=1, bias=False),
                nn.BatchNorm1d(48),
                nn.ReLU(inplace=True),
            )
            self.dropout = nn.Dropout(0.20)
            self.use_context = use_context
            head_in = 96 + (8 if use_context else 0)
            self.head = nn.Linear(head_in, num_classes)

        def forward(self, x: torch.Tensor, ctx: torch.Tensor | None = None) -> torch.Tensor:
            h = self.block1(x)
            h = self.block2(h)
            h = self.block3(h)
            avg_pool = torch.mean(h, dim=-1)
            max_pool = torch.amax(h, dim=-1)
            emb = torch.cat([avg_pool, max_pool], dim=-1)
            if self.use_context:
                if ctx is None:
                    ctx = torch.zeros((x.shape[0], 8), dtype=x.dtype, device=x.device)
                emb = torch.cat([emb, ctx], dim=-1)
            return self.head(self.dropout(emb))

    return TitanShadowCNN1D()


def boundary_error_stats(true_labels: Sequence[str], pred_labels: Sequence[str], window_seconds: float = 10.0) -> dict[str, float]:
    """Legacy nearest-edge descriptive heuristic for a single contiguous label run.

    Not valid physical timing evidence for label-aligned/compressed windows,
    independent subjects, or missing intervals. Use fixed-clock episode metrics.
    """
    def transitions(seq: Sequence[str]) -> list[int]:
        return [i for i in range(1, len(seq)) if seq[i] != seq[i - 1]]

    t_true = transitions(true_labels)
    t_pred = transitions(pred_labels)
    if not t_true:
        return {"true_transitions": 0.0, "pred_transitions": float(len(t_pred)), "mean_boundary_error_s": 0.0}
    if not t_pred:
        return {"true_transitions": float(len(t_true)), "pred_transitions": 0.0, "mean_boundary_error_s": float(len(true_labels)) * window_seconds}
    errs = [min(abs(t - p) for p in t_pred) * window_seconds for t in t_true]
    return {
        "true_transitions": float(len(t_true)),
        "pred_transitions": float(len(t_pred)),
        "mean_boundary_error_s": round(sum(errs) / len(errs), 3),
    }


def classification_summary(
    y_true: Sequence[str],
    y_pred: Sequence[str],
    known_labels: Sequence[str],
    *,
    unknown_label: str = "unknown_jump",
    abstain_label: str = "abstain",
) -> dict[str, object]:
    """Score aligned labels; known-only accuracy is not overall accepted precision."""
    known_labels = tuple(known_labels)
    known_set = set(known_labels)
    if (len(y_true) != len(y_pred) or not known_labels
            or len(known_set) != len(known_labels)
            or unknown_label == abstain_label or {unknown_label, abstain_label} & known_set):
        raise ValueError("invalid classification evaluation shape or labels")
    if any(y not in known_set and y != unknown_label for y in y_true):
        raise ValueError("unsupported truth label")
    if any(y not in known_set and y != abstain_label for y in y_pred):
        raise ValueError("unsupported prediction label")
    known_total = 0
    known_accepted = 0
    known_correct = 0
    unknown_total = 0
    unknown_rejected = 0

    tp = {c: 0 for c in known_labels}
    fp = {c: 0 for c in known_labels}
    fn = {c: 0 for c in known_labels}

    confusion = {y: dict.fromkeys((*known_labels, abstain_label), 0)
                 for y in (*known_labels, unknown_label)}
    for yt, yp in zip(y_true, y_pred):
        confusion[yt][yp] += 1
        if yt == unknown_label:
            unknown_total += 1
            if yp == abstain_label:
                unknown_rejected += 1
            elif yp in fp:
                fp[yp] += 1
        elif yt in known_set:
            known_total += 1
            if yp != abstain_label:
                known_accepted += 1
                if yp == yt:
                    known_correct += 1
                    tp[yt] += 1
                else:
                    fn[yt] += 1
                    if yp in fp:
                        fp[yp] += 1
            else:
                fn[yt] += 1

    f1s: list[float] = []
    precs: list[float] = []
    recs: list[float] = []
    for c in known_labels:
        denom_p = tp[c] + fp[c]
        denom_r = tp[c] + fn[c]
        p = tp[c] / denom_p if denom_p > 0 else 0.0
        r = tp[c] / denom_r if denom_r > 0 else 0.0
        f = (2 * p * r / (p + r)) if (p + r) > 0 else 0.0
        precs.append(p)
        recs.append(r)
        f1s.append(f)

    unknown_false_accepted = unknown_total - unknown_rejected
    accepted_total = known_accepted + unknown_false_accepted
    return {
        "known_total": float(known_total),
        "known_accepted": float(known_accepted),
        "known_correct": float(known_correct),
        "coverage": round(known_accepted / known_total, 4) if known_total else 0.0,
        # Legacy key retains exact known-only definition for historical comparison.
        "accepted_accuracy": round(known_correct / known_accepted, 4) if known_accepted else 0.0,
        "known_accepted_accuracy": round(known_correct / known_accepted, 4) if known_accepted else 0.0,
        "accepted_precision_including_unknown": round(known_correct / accepted_total, 4) if accepted_total else None,
        "accepted_total": accepted_total,
        "unknown_false_accepted": unknown_false_accepted,
        "confusion": confusion,
        "overall_known_accuracy": round(known_correct / known_total, 4) if known_total else 0.0,
        "macro_precision": round(sum(precs) / len(precs), 4) if precs else 0.0,
        "macro_recall": round(sum(recs) / len(recs), 4) if recs else 0.0,
        "macro_f1": round(sum(f1s) / len(f1s), 4) if f1s else 0.0,
        "unknown_total": float(unknown_total),
        "unknown_rejected": float(unknown_rejected),
        "unknown_rejection_rate": round(unknown_rejected / unknown_total, 4) if unknown_total else 0.0,
        "unknown_false_accept_rate": round((unknown_total - unknown_rejected) / unknown_total, 4) if unknown_total else 0.0,
    }
