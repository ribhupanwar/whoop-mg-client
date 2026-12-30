"""Head-to-head shadow benchmark on the frozen 9-subject wrist-only MHEALTH split.

Compares on identical disjoint splits: TRAIN=(2,3,4,5), CAL=(6,7), TEST=(8,9,10):
  1. Existing baseline: `whoop.accuracy.activity_family` (production baseline)
  2. Existing TITAN: `whoop.titan_activity_intelligence` (hierarchical multi-prototype)
  3. Shadow candidate: `whoop.titan_neural_shadow` (compact 1D CNN, CPU FP32 + temporal EMA)

Classification metrics on the historical label-aligned windows are retained
for comparison, not physical timing. Temporal evidence is evaluated on the
fixed nominal sample clock, keeping unlabelled sensor context and gaps.
Use --baseline-only for a dependency-free paired replay.

Run with PyTorch venv:
  C:\\STRAP-MCP\\venvs\\titan\\Scripts\\python.exe -m tools.benchmark_titan_hybrid_cnn_shadow C:\\STRAP-MCP\\datasets\\mhealth\\MHEALTHDATASET
"""

from __future__ import annotations

import argparse
import json
import math
from pathlib import Path
import time

from tools.benchmark_activity_mhealth import CALIBRATION, LABELS, TEST, TRAIN
from tools.titan_temporal_evidence import fixed_clock_evaluation
from whoop.accuracy.activity_family import MHEALTH_DOMAIN, features as af_features, fit as af_fit
from whoop.accuracy.activity_family_calibration import calibrate as af_calibrate
from whoop.titan_activity_intelligence import (
    calibrate_titan_classifier,
    extract_titan_cardio_features,
    fit_titan_classifier,
    score_titan_classifier,
)
from whoop.titan_neural_shadow import (
    build_orientation_aware_tensor,
    build_torch_cnn,
    classification_summary,
    estimate_cnn_macs,
    fit_open_set_threshold,
    fit_temperature_scaling,
    softmax_row,
)


def softmax_np(logits, temperature: float = 1.0):
    import numpy as np
    return np.asarray([softmax_row(row.tolist(), temperature) for row in logits], dtype=np.float64)


def load_raw_windows(root: Path, subjects: tuple[int, ...]) -> list[tuple[int, list[list[float]], str]]:
    """Load exact same 500-sample (10s @ 50Hz -> 100 @ 10Hz) right-wrist windows as baseline."""
    rows: list[tuple[int, list[list[float]], str]] = []
    for subj in subjects:
        path = root / f"mHealth_subject{subj}.log"
        buf: list[list[float]] = []
        prev_label = None
        with path.open(encoding="utf-8") as f:
            for line in f:
                p = line.split()
                try:
                    raw_lbl = int(p[23]) if len(p) == 24 else 0
                    vals = [float(v) for v in p[14:20]]
                except (ValueError, IndexError):
                    raw_lbl, vals = 0, []
                if raw_lbl not in LABELS or len(vals) != 6 or not all(map(math.isfinite, vals)):
                    prev_label, buf = None, []
                    continue
                if raw_lbl != prev_label:
                    buf, prev_label = [], raw_lbl
                buf.append([v / 9.80665 if i < 3 else v for i, v in enumerate(vals)])
                if len(buf) == 500:
                    axes = [[sum(r[k] for r in buf[i : i + 5]) / 5.0 for i in range(0, 500, 5)] for k in range(6)]
                    if all(math.isfinite(v) for a in axes for v in a):
                        rows.append((subj, axes, LABELS[raw_lbl]))
                    buf = []
    return rows


def run_benchmark(root: Path, *, seed: int = 20261223, epochs: int = 45,
                  baseline_only: bool = False) -> dict:
    train_rows = load_raw_windows(root, TRAIN)
    cal_rows = load_raw_windows(root, CALIBRATION)
    test_rows = load_raw_windows(root, TEST)

    # Verify explicit nonempty frozen subject membership, including in -O.
    groups = ({r[0] for r in train_rows}, {r[0] for r in cal_rows}, {r[0] for r in test_rows})
    if (groups != (set(TRAIN), set(CALIBRATION), set(TEST))
            or groups[0] & groups[1] or groups[0] & groups[2] or groups[1] & groups[2]):
        raise ValueError("invalid or incomplete frozen subject split")
    known_labels = sorted({y for _, _, y in train_rows if y != "unknown_jump"})
    if set(known_labels) != set(LABELS.values()) - {"unknown_jump"}:
        raise ValueError("incomplete known training label set")
    lbl_to_idx = {l: i for i, l in enumerate(known_labels)}
    y_test = [y for _, _, y in test_rows]

    # 1. Existing activity_family baseline
    af_train = [(af_features(axes), y) for _, axes, y in train_rows if y != "unknown_jump"]
    af_cal = [(af_features(axes), y) for _, axes, y in cal_rows if y != "unknown_jump"]
    af_model = af_fit([(v, y) for v, y in af_train if v is not None], MHEALTH_DOMAIN)
    af_pol = af_calibrate(af_model, [(v, y) for v, y in af_cal if v is not None], MHEALTH_DOMAIN)

    t0 = time.perf_counter()
    af_closed_preds = []
    af_open_preds = []
    for _, axes, _ in test_rows:
        fv = af_features(axes)
        ranks = af_model.rank(fv, MHEALTH_DOMAIN)
        dec = af_pol.decide(fv, MHEALTH_DOMAIN)
        af_closed_preds.append(ranks[0][0])
        af_open_preds.append(dec or "abstain")
    af_ms = (time.perf_counter() - t0) * 1000.0 / max(1, len(test_rows))

    # 2. Existing TITAN hierarchical multi-prototype classifier
    titan_train: dict[str, list] = {}
    for _, a, y in train_rows:
        if y == "unknown_jump":
            continue
        titan_train.setdefault(y, []).append(
            extract_titan_cardio_features(a[0], a[1], a[2], a[3], a[4], a[5], sample_rate_hz=10.0)
        )
    titan_cal = [
        (y, extract_titan_cardio_features(a[0], a[1], a[2], a[3], a[4], a[5], sample_rate_hz=10.0))
        for _, a, y in cal_rows if y != "unknown_jump"
    ]
    titan_bundle = fit_titan_classifier(titan_train, k_per_class=2, top_k=3)
    titan_bundle = calibrate_titan_classifier(titan_bundle, titan_cal)

    t0 = time.perf_counter()
    titan_closed_preds = []
    titan_open_preds = []
    for _, a, _ in test_rows:
        fv = extract_titan_cardio_features(a[0], a[1], a[2], a[3], a[4], a[5], sample_rate_hz=10.0)
        p = score_titan_classifier(fv, titan_bundle, use_calibrated_limits=True)
        titan_closed_preds.append(p.top_label or "abstain")
        titan_open_preds.append(p.accepted_label or "abstain")
    titan_ms = (time.perf_counter() - t0) * 1000.0 / max(1, len(test_rows))

    def fixed_subjects():
        for subject in TEST:
            with (root / f"mHealth_subject{subject}.log").open(encoding="utf-8") as f:
                yield subject, f

    def baseline_prediction(axes):
        fv = af_features(axes)
        return (af_pol.decide(fv, MHEALTH_DOMAIN) if fv is not None else None) or "abstain"

    def titan_prediction(a):
        fv = extract_titan_cardio_features(*a, sample_rate_hz=10.0)
        return score_titan_classifier(fv, titan_bundle, use_calibrated_limits=True).accepted_label or "abstain"

    predictors = {"activity_family": baseline_prediction, "titan_hierarchical": titan_prediction}
    af_sum = classification_summary(y_test, af_open_preds, known_labels)
    af_closed = classification_summary(y_test, af_closed_preds, known_labels)
    ti_sum = classification_summary(y_test, titan_open_preds, known_labels)
    ti_closed = classification_summary(y_test, titan_closed_preds, known_labels)
    report = {
        "split": {"train_subjects": list(TRAIN), "cal_subjects": list(CALIBRATION), "test_subjects": list(TEST)},
        "window_counts": {"train_known": len(af_train), "cal_known": len(af_cal), "test_total": len(test_rows)},
        "known_labels": known_labels,
        "label_aligned_note": "Historical classification comparison only; not stream timing or transition evidence.",
        "activity_family_baseline": {
            "open_set": af_sum,
            "closed_set_accuracy": af_closed["overall_known_accuracy"],
            "closed_set_macro_f1": af_closed["macro_f1"],
            "latency_ms_per_window": round(af_ms, 4),
        },
        "titan_hierarchical_baseline": {
            "open_set": ti_sum,
            "closed_set_accuracy": ti_closed["overall_known_accuracy"],
            "closed_set_macro_f1": ti_closed["macro_f1"],
            "latency_ms_per_window": round(titan_ms, 4),
        },
    }
    if baseline_only:
        report["fixed_clock_temporal_replay"] = fixed_clock_evaluation(fixed_subjects(), known_labels, predictors)
        report["cnn_status"] = "not_run_baseline_only"
        return report

    # Keep dependencies optional for actual stdlib-only baseline validation.
    import numpy as np
    import torch
    import torch.nn as nn
    torch.manual_seed(seed)
    np.random.seed(seed)
    torch.set_num_threads(1)

    # 3. Shadow lightweight 1D CNN (9-ch orientation-aware tensor)
    def make_xy(rows, include_unknown=False):
        xs, ys = [], []
        for _, axes, y in rows:
            if y == "unknown_jump" and not include_unknown:
                continue
            xs.append(build_orientation_aware_tensor(axes))
            ys.append(lbl_to_idx.get(y, -1))
        return np.asarray(xs, dtype=np.float32), np.asarray(ys, dtype=np.int64)

    x_tr, y_tr = make_xy(train_rows)
    x_ca, y_ca = make_xy(cal_rows)
    x_te, _ = make_xy(test_rows, include_unknown=True)

    # Fit channel normalization strictly on training subjects
    mean = x_tr.mean(axis=(0, 2), keepdims=True)
    std = np.maximum(x_tr.std(axis=(0, 2), keepdims=True), 1e-4)
    x_tr_n = (x_tr - mean) / std
    x_ca_n = (x_ca - mean) / std
    x_te_n = (x_te - mean) / std

    model = build_torch_cnn(num_classes=len(known_labels), in_channels=9, use_context=False)
    opt = torch.optim.AdamW(model.parameters(), lr=3e-3, weight_decay=1e-3)
    loss_fn = nn.CrossEntropyLoss(label_smoothing=0.05)

    # Train strictly on TRAIN subjects with light axis-roll/noise jitter augmentation
    xt = torch.from_numpy(x_tr_n)
    yt = torch.from_numpy(y_tr)
    model.train()
    train_t0 = time.perf_counter()
    for _ in range(epochs):
        perm = torch.randperm(len(xt))
        for i in range(0, len(xt), 16):
            idx = perm[i : i + 16]
            xb = xt[idx] + 0.03 * torch.randn_like(xt[idx])
            opt.zero_grad()
            loss = loss_fn(model(xb), yt[idx])
            loss.backward()
            opt.step()
    train_s = time.perf_counter() - train_t0

    model.eval()
    with torch.no_grad():
        cal_logits = model(torch.from_numpy(x_ca_n)).numpy()
        # Time per-window single-item CPU inference (honest batch=1 latency)
        t0 = time.perf_counter()
        test_logits_list = []
        for i in range(len(x_te_n)):
            inp = torch.from_numpy(x_te_n[i : i + 1])
            test_logits_list.append(model(inp).numpy()[0])
        cnn_ms = (time.perf_counter() - t0) * 1000.0 / max(1, len(x_te_n))
        test_logits = np.stack(test_logits_list, axis=0)

    temp = fit_temperature_scaling(cal_logits.tolist(), y_ca.tolist())
    cal_probs = softmax_np(cal_logits, temp)
    thresh = fit_open_set_threshold(cal_probs.tolist(), y_ca.tolist(), target_accept_rate=0.90)

    test_probs = softmax_np(test_logits, temp)
    cnn_closed_preds = [known_labels[int(np.argmax(p))] for p in test_probs]
    cnn_open_preds = [
        known_labels[int(np.argmax(p))] if float(np.max(p)) >= thresh else "abstain"
        for p in test_probs
    ]

    # Top-3 recall on known test rows
    top3_hits = 0
    known_n = 0
    for p, yt_lbl in zip(test_probs, y_test):
        if yt_lbl == "unknown_jump":
            continue
        known_n += 1
        top3 = [known_labels[i] for i in np.argsort(p)[::-1][:3]]
        if yt_lbl in top3:
            top3_hits += 1

    cn_sum = classification_summary(y_test, cnn_open_preds, known_labels)
    cn_closed = classification_summary(y_test, cnn_closed_preds, known_labels)

    def cnn_probability(axes):
        tensor = np.asarray([build_orientation_aware_tensor(axes)], dtype=np.float32)
        with torch.no_grad():
            logits = model(torch.from_numpy((tensor - mean) / std)).numpy()[0]
        return softmax_row(logits.tolist(), temp)

    report["fixed_clock_temporal_replay"] = fixed_clock_evaluation(
        fixed_subjects(), known_labels, predictors,
        probability_predictor=cnn_probability, threshold=thresh,
    )
    report["titan_shadow_1d_cnn"] = {
        "open_set": cn_sum,
        "closed_set_accuracy": cn_closed["overall_known_accuracy"],
        "closed_set_macro_f1": cn_closed["macro_f1"],
        "top3_known_accuracy": round(top3_hits / max(1, known_n), 4),
        "temperature": round(temp, 4),
        "open_set_threshold": round(thresh, 4),
        "train_seconds": round(train_s, 3),
        "latency_ms_per_window_cpu_batch1": round(cnn_ms, 4),
        "complexity": estimate_cnn_macs(seq_len=100, in_channels=9, num_classes=len(known_labels)),
        "note": "Shadow only; label-aligned timing and compressed EMA are not temporal evidence. See fixed-clock replay.",
    }
    return report


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("root", type=Path)
    p.add_argument("--seed", type=int, default=20261223)
    p.add_argument("--epochs", type=int, default=45)
    p.add_argument("--baseline-only", action="store_true", help="Run both unchanged baselines without optional PyTorch.")
    p.add_argument("--out", type=Path, default=None)
    args = p.parse_args()
    res = run_benchmark(args.root, seed=args.seed, epochs=args.epochs, baseline_only=args.baseline_only)
    text = json.dumps(res, indent=2)
    if args.out is not None:
        args.out.write_text(text, encoding="utf-8")
    print(text)


if __name__ == "__main__":
    main()
