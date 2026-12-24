"""Head-to-head shadow benchmark on the frozen 9-subject wrist-only MHEALTH split.

Compares on identical disjoint splits: TRAIN=(2,3,4,5), CAL=(6,7), TEST=(8,9,10):
  1. Existing baseline: `whoop.accuracy.activity_family` (production baseline)
  2. Existing TITAN: `whoop.titan_activity_intelligence` (hierarchical multi-prototype)
  3. Shadow candidate: `whoop.titan_neural_shadow` (compact 1D CNN, CPU FP32 + temporal EMA)

Run with PyTorch venv:
  C:\\STRAP-MCP\\venvs\\titan\\Scripts\\python.exe -m tools.benchmark_titan_hybrid_cnn_shadow C:\\STRAP-MCP\\datasets\\mhealth\\MHEALTHDATASET
"""

from __future__ import annotations

import argparse
import json
import math
from pathlib import Path
import time

import numpy as np
import torch
import torch.nn as nn

from tools.benchmark_activity_mhealth import CALIBRATION, LABELS, TEST, TRAIN
from whoop.accuracy.activity_family import MHEALTH_DOMAIN, features as af_features, fit as af_fit
from whoop.accuracy.activity_family_calibration import calibrate as af_calibrate
from whoop.titan_activity_intelligence import (
    calibrate_titan_classifier,
    extract_titan_cardio_features,
    fit_titan_classifier,
    score_titan_classifier,
)
from whoop.titan_neural_shadow import (
    aggregate_temporal_probabilities,
    boundary_error_stats,
    build_orientation_aware_tensor,
    build_torch_cnn,
    classification_summary,
    estimate_cnn_macs,
    fit_open_set_threshold,
    fit_temperature_scaling,
    softmax_row,
)


def softmax_np(logits: np.ndarray, temperature: float = 1.0) -> np.ndarray:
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
                    rows.append((subj, axes, LABELS[raw_lbl]))
                    buf = []
    return rows


def run_benchmark(root: Path, *, seed: int = 20261223, epochs: int = 45) -> dict:
    torch.manual_seed(seed)
    np.random.seed(seed)
    torch.set_num_threads(1)

    train_rows = load_raw_windows(root, TRAIN)
    cal_rows = load_raw_windows(root, CALIBRATION)
    test_rows = load_raw_windows(root, TEST)

    # Assert strict subject disjointness
    assert not ({r[0] for r in train_rows} & {r[0] for r in cal_rows})
    assert not ({r[0] for r in train_rows} & {r[0] for r in test_rows})
    assert not ({r[0] for r in cal_rows} & {r[0] for r in test_rows})

    known_labels = sorted({y for _, _, y in train_rows if y != "unknown_jump"})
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

    # Temporal EMA probability aggregation per subject (no cross-subject bleed)
    cnn_ema_preds: list[str] = []
    pos = 0
    for subj in TEST:
        n_sub = sum(1 for r in test_rows if r[0] == subj)
        agg = aggregate_temporal_probabilities(test_probs[pos : pos + n_sub].tolist(), alpha=0.65)
        for p in agg:
            pa = np.asarray(p)
            cnn_ema_preds.append(known_labels[int(np.argmax(pa))] if float(np.max(pa)) >= thresh else "abstain")
        pos += n_sub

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

    af_sum = classification_summary(y_test, af_open_preds, known_labels)
    af_closed = classification_summary(y_test, af_closed_preds, known_labels)
    ti_sum = classification_summary(y_test, titan_open_preds, known_labels)
    ti_closed = classification_summary(y_test, titan_closed_preds, known_labels)
    cn_sum = classification_summary(y_test, cnn_open_preds, known_labels)
    cn_closed = classification_summary(y_test, cnn_closed_preds, known_labels)
    cn_ema = classification_summary(y_test, cnn_ema_preds, known_labels)

    return {
        "split": {"train_subjects": list(TRAIN), "cal_subjects": list(CALIBRATION), "test_subjects": list(TEST)},
        "window_counts": {"train_known": len(x_tr), "cal_known": len(x_ca), "test_total": len(test_rows)},
        "known_labels": known_labels,
        "activity_family_baseline": {
            "open_set": af_sum,
            "closed_set_accuracy": af_closed["overall_known_accuracy"],
            "closed_set_macro_f1": af_closed["macro_f1"],
            "latency_ms_per_window": round(af_ms, 4),
            "boundary_error": boundary_error_stats(y_test, af_open_preds),
        },
        "titan_hierarchical_baseline": {
            "open_set": ti_sum,
            "closed_set_accuracy": ti_closed["overall_known_accuracy"],
            "closed_set_macro_f1": ti_closed["macro_f1"],
            "latency_ms_per_window": round(titan_ms, 4),
            "boundary_error": boundary_error_stats(y_test, titan_open_preds),
        },
        "titan_shadow_1d_cnn": {
            "open_set": cn_sum,
            "open_set_temporal_ema": cn_ema,
            "closed_set_accuracy": cn_closed["overall_known_accuracy"],
            "closed_set_macro_f1": cn_closed["macro_f1"],
            "top3_known_accuracy": round(top3_hits / max(1, known_n), 4),
            "temperature": round(temp, 4),
            "open_set_threshold": round(thresh, 4),
            "train_seconds": round(train_s, 3),
            "latency_ms_per_window_cpu_batch1": round(cnn_ms, 4),
            "boundary_error": boundary_error_stats(y_test, cnn_open_preds),
            "boundary_error_temporal_ema": boundary_error_stats(y_test, cnn_ema_preds),
            "complexity": estimate_cnn_macs(seq_len=100, in_channels=9, num_classes=len(known_labels)),
            "note": "Shadow research only; no CoreML weight file exported (coremltools unavailable on Windows host).",
        },
    }


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("root", type=Path)
    p.add_argument("--seed", type=int, default=20261223)
    p.add_argument("--epochs", type=int, default=45)
    p.add_argument("--out", type=Path, default=None)
    args = p.parse_args()
    res = run_benchmark(args.root, seed=args.seed, epochs=args.epochs)
    text = json.dumps(res, indent=2)
    if args.out is not None:
        args.out.write_text(text, encoding="utf-8")
    print(text)


if __name__ == "__main__":
    main()
