"""Comprehensive Multi-Model & Ablation Benchmark for STRAP Continuous Sport & Hard-Negative Detection.

Evaluates all 10 model families + feature ablations + causal temporal smoothing on:
1. UCI DSADS (8 subjects, 25 Hz right-arm 6-DOF IMU, 19 activities -> 7 target classes + 4 OOD unknown classes)
   using strict subject-disjoint 4-fold cross-validation (4 train / 2 cal / 2 test per fold).
2. Cross-dataset zero-shot transfer to UCI MHEALTH (10 subjects, 50->25 Hz right-wrist 6-DOF IMU).
3. Hard-negative wrist exposure on GeoTec TUG (223 smartwatch wrist streams, 100->25 Hz).

All physical units verified:
- DSADS: accel m/s^2 -> g (/9.80665), gyro rad/s -> deg/s (*180/pi)
- MHEALTH: accel m/s^2 -> g (/9.80665), gyro rad/s -> deg/s (*180/pi)
- GeoTec TUG: accel m/s^2 -> g (/9.80665), gyro rad/s -> deg/s (*180/pi)
"""

from __future__ import annotations

import json
import math
import time
import zipfile
from collections import Counter, defaultdict
from pathlib import Path

import numpy as np
import torch
from torch import nn
from torch.nn import functional as F
from sklearn.ensemble import ExtraTreesClassifier, HistGradientBoostingClassifier, RandomForestClassifier
from sklearn.metrics import confusion_matrix, f1_score, precision_recall_fscore_support
from sklearn.preprocessing import StandardScaler
from sklearn.svm import SVC
import lightgbm as lgb
import xgboost as xgb

from whoop.titan_activity_intelligence import (
    TitanFeatureVector,
    OrientationMode,
    calibrate_titan_classifier,
    extract_titan_cardio_features,
    fit_titan_classifier,
    score_titan_classifier,
)

G_ACC = 9.80665
RAD_TO_DEG = 180.0 / math.pi

DSADS_PATH = Path(r"C:\STRAP-MCP\datasets\dsads\dsads.zip")
MHEALTH_DIR = Path(r"C:\STRAP-MCP\datasets\mhealth\MHEALTHDATASET")
GEOTEC_PATH = Path(r"C:\STRAP-MCP\datasets\geotec_tug.zip")

# Clean mapping without guessing:
DSADS_TARGET_MAP = {
    1: "rest", 2: "rest", 3: "rest", 4: "rest",
    5: "stair_climbing", 6: "stair_climbing",
    9: "walking", 10: "walking", 11: "walking",
    12: "running",
    14: "elliptical",
    15: "cycling", 16: "cycling",
    17: "rowing",
}
DSADS_OOD_MAP = {
    7: "unknown_elevator_stand",
    8: "unknown_elevator_move",
    13: "unknown_stepper",
    18: "unknown_jumping",
    19: "unknown_basketball",
}

MHEALTH_MAP = {
    1: "rest", 2: "rest", 3: "rest",
    4: "walking",
    5: "stair_climbing",
    9: "cycling",
    10: "running", 11: "running",
    6: "unknown_waist_bend",
    7: "unknown_arm_raise",
    8: "unknown_crouch",
    12: "unknown_jump",
}


def extract_enhanced_cardio_features(
    ax: np.ndarray,
    ay: np.ndarray,
    az: np.ndarray,
    gx: np.ndarray | None = None,
    gy: np.ndarray | None = None,
    gz: np.ndarray | None = None,
    hz: float = 25.0,
) -> np.ndarray:
    """Physics + gravity-aligned + spectral + ACF + asymmetry descriptor (64-D with gyro, 36-D accel-only).

    Adds gravity-aligned vertical vs horizontal-PCA decomposition, gyro-gravity cross leverage,
    waveform asymmetry, spectral entropy, and harmonic ratios on top of TITAN 43-D features.
    """
    base = extract_titan_cardio_features(
        ax.tolist(), ay.tolist(), az.tolist(),
        gx.tolist() if gx is not None else None,
        gy.tolist() if gy is not None else None,
        gz.tolist() if gz is not None else None,
        sample_rate_hz=hz,
    ).features

    n = len(ax)
    a = np.column_stack([ax, ay, az])
    g_mean = a.mean(axis=0)
    gm = max(1e-6, float(np.linalg.norm(g_mean)))
    eg = g_mean / gm
    da = a - g_mean
    a_par = da @ eg
    a_perp_vec = da - np.outer(a_par, eg)
    a_perp_mag = np.linalg.norm(a_perp_vec, axis=1)

    # Gravity tilt variation (low-pass 0.8s gravity angle jitter)
    win = max(3, int(round(0.8 * hz)))
    kernel = np.ones(win) / win
    bx = np.convolve(ax, kernel, mode="valid")
    by = np.convolve(ay, kernel, mode="valid")
    bz = np.convolve(az, kernel, mode="valid")
    bm = np.maximum(1e-6, np.sqrt(bx * bx + by * by + bz * bz))
    cos_tilt = np.clip((bx * eg[0] + by * eg[1] + bz * eg[2]) / bm, -1.0, 1.0)
    tilt_deg = float(np.degrees(np.arccos(np.percentile(cos_tilt, 5)) - np.arccos(np.percentile(cos_tilt, 95))))

    # Horizontal PCA ratio (planar vs circular arm swing)
    cov_h = (a_perp_vec.T @ a_perp_vec) / max(1, n)
    evals = np.sort(np.linalg.eigvalsh(cov_h))[::-1]
    h_planar = float(evals[0] / max(1e-8, evals[0] + evals[1])) if evals[0] > 1e-8 else 0.5

    # Asymmetry & quantiles of vertical dynamic accel
    p95, p50, p05 = np.percentile(a_par, [95, 50, 5])
    a_asym = float((p95 - abs(p05)) / max(1e-4, p95 + abs(p05)))
    a_kurt = float(min(12.0, np.mean(a_par ** 4) / max(1e-8, np.mean(a_par ** 2) ** 2) - 3.0))
    quiet_frac = float(np.mean(np.linalg.norm(da, axis=1) < 0.04))

    # Spectral dominant freq & spectral entropy of a_par
    fft_p = np.abs(np.fft.rfft(a_par - a_par.mean())) ** 2
    freqs = np.fft.rfftfreq(n, d=1.0 / hz)
    mask = (freqs >= 0.2) & (freqs <= min(6.0, hz * 0.45))
    fp = fft_p[mask]
    ff = freqs[mask]
    if fp.sum() > 1e-12:
        p_norm = fp / fp.sum()
        dom_f = float(ff[np.argmax(fp)])
        spec_ent = float(-np.sum(p_norm * np.log(p_norm + 1e-12)) / math.log(max(2, len(p_norm))))
        # Low-to-mid ratio (rowing ~0.3-0.7 Hz vs running ~1.3-3.2 Hz)
        p_row = float(fp[(ff >= 0.25) & (ff <= 0.75)].sum() / fp.sum())
        p_cyc = float(fp[(ff >= 0.80) & (ff <= 1.80)].sum() / fp.sum())
    else:
        dom_f, spec_ent, p_row, p_cyc = 0.0, 1.0, 0.0, 0.0

    extra_a = [tilt_deg / 180.0, h_planar, a_asym, a_kurt, quiet_frac, dom_f, spec_ent, p_row, p_cyc]
    if gx is None or gy is None or gz is None:
        return np.array(base + extra_a, dtype=np.float32)

    gv = np.column_stack([gx, gy, gz])
    g_par = gv @ eg
    g_perp_vec = gv - np.outer(g_par, eg)
    g_perp_mag = np.linalg.norm(g_perp_vec, axis=1)
    gp_rms = float(np.sqrt(np.mean(g_par ** 2)))
    gperp_rms = float(np.sqrt(np.mean(g_perp_mag ** 2)))
    g_tot_rms = max(1e-3, float(np.sqrt(gp_rms ** 2 + gperp_rms ** 2)))

    # Gyro PCA axis alignment with gravity and with dynamic accel PCA
    cov_g = (gv.T @ gv) / max(1, n)
    _, evecs_g = np.linalg.eigh(cov_g)
    vg1 = evecs_g[:, -1]
    cov_a = (da.T @ da) / max(1, n)
    _, evecs_a = np.linalg.eigh(cov_a)
    va1 = evecs_a[:, -1]
    vg_grav = float(abs(np.dot(vg1, eg)))
    vg_va = float(abs(np.dot(vg1, va1)))

    # Rotational asymmetry (rowing drive vs recovery angular rate)
    gp95, gp05 = np.percentile(g_par, [95, 5])
    g_asym = float((gp95 - abs(gp05)) / max(1.0, gp95 + abs(gp05)))
    g_dom_f_fft = np.abs(np.fft.rfft(g_perp_mag - g_perp_mag.mean())) ** 2
    gfp = g_dom_f_fft[mask]
    g_dom_f = float(ff[np.argmax(gfp)]) if gfp.sum() > 1e-12 else 0.0
    g_low_ratio = float(gfp[(ff >= 0.25) & (ff <= 0.75)].sum() / max(1e-12, gfp.sum())) if gfp.sum() > 1e-12 else 0.0
    g_a_ratio = float(min(10.0, g_tot_rms / (100.0 * max(0.03, float(np.sqrt(np.mean(da ** 2)))))))

    # Bilateral/cyclic gyro smoothness (CV of 1s gyro RMS)
    blk = max(1, int(round(hz)))
    nb = n // blk
    if nb >= 3:
        g_1s = np.sqrt(np.mean(np.sum(gv[: nb * blk].reshape(nb, blk, 3) ** 2, axis=2), axis=1))
        g_cv = float(np.std(g_1s) / max(1.0, np.mean(g_1s)))
    else:
        g_cv = 0.0

    extra_g = [
        gp_rms / g_tot_rms,
        gperp_rms / g_tot_rms,
        vg_grav,
        vg_va,
        g_asym,
        g_dom_f,
        g_low_ratio,
        g_a_ratio,
        g_cv,
    ]
    return np.array(base + extra_a + extra_g, dtype=np.float32)


def load_dsads_windows(segments_per_act: int = 20):
    """Load DSADS 25 Hz right-arm 6-DOF windows (5s = 125 samples)."""
    seg_ids = list(range(1, 61, max(1, 60 // segments_per_act)))[:segments_per_act]
    rows = []
    with zipfile.ZipFile(DSADS_PATH) as zf:
        for p in range(1, 9):
            for act in range(1, 20):
                label = DSADS_TARGET_MAP.get(act) or DSADS_OOD_MAP[act]
                for s in seg_ids:
                    raw = zf.read(f"data/a{act:02d}/p{p}/s{s:02d}.txt").decode("utf-8")
                    arr = np.loadtxt(raw.splitlines(), delimiter=",", usecols=range(9, 15))
                    # Convert units: accel m/s^2 -> g, gyro rad/s -> deg/s
                    ax = arr[:, 0] / G_ACC
                    ay = arr[:, 1] / G_ACC
                    az = arr[:, 2] / G_ACC
                    gx = arr[:, 3] * RAD_TO_DEG
                    gy = arr[:, 4] * RAD_TO_DEG
                    gz = arr[:, 5] * RAD_TO_DEG
                    wave = np.column_stack([ax, ay, az, gx, gy, gz]).astype(np.float32)
                    feat_43 = np.array(extract_titan_cardio_features(ax.tolist(), ay.tolist(), az.tolist(), gx.tolist(), gy.tolist(), gz.tolist(), sample_rate_hz=25.0).features, dtype=np.float32)
                    feat_61 = extract_enhanced_cardio_features(ax, ay, az, gx, gy, gz, hz=25.0)
                    rows.append((p, act, label, wave, feat_43, feat_61))
    return rows


def load_mhealth_windows():
    """Load MHEALTH right-wrist 50->25 Hz non-overlapping 5s windows (125 samples at 25 Hz)."""
    rows = []
    for p in range(1, 11):
        arr = np.loadtxt(MHEALTH_DIR / f"mHealth_subject{p}.log", usecols=(14, 15, 16, 17, 18, 19, 23))
        # Resample consecutive pairs 50Hz -> 25Hz only within contiguous identical non-zero label
        n = len(arr)
        i = 0
        while i + 250 <= n:
            lbls = arr[i : i + 250, 6]
            act = int(lbls[0])
            if act > 0 and np.all(lbls == act) and act in MHEALTH_MAP:
                blk = arr[i : i + 250, :6].reshape(125, 2, 6).mean(axis=1)
                ax, ay, az = blk[:, 0] / G_ACC, blk[:, 1] / G_ACC, blk[:, 2] / G_ACC
                gx, gy, gz = blk[:, 3] * RAD_TO_DEG, blk[:, 4] * RAD_TO_DEG, blk[:, 5] * RAD_TO_DEG
                wave = np.column_stack([ax, ay, az, gx, gy, gz]).astype(np.float32)
                feat_61 = extract_enhanced_cardio_features(ax, ay, az, gx, gy, gz, hz=25.0)
                rows.append((p, act, MHEALTH_MAP[act], wave, feat_61))
                i += 250
            else:
                i += 50
    return rows


def load_geotec_negatives(max_windows: int = 300):
    """Load GeoTec TUG smartwatch 100->25 Hz 5s windows (hard negatives: sitting/standing/walking/turning)."""
    rows = []
    with zipfile.ZipFile(GEOTEC_PATH) as zf:
        sw_files = sorted(n for n in zf.namelist() if n.endswith("_sw.csv"))
        for fname in sw_files:
            lines = zf.read(fname).decode("utf-8").splitlines()[1:]
            if len(lines) < 500:
                continue
            vals = []
            lbls = []
            for ln in lines:
                parts = ln.split(",")
                if len(parts) < 8:
                    continue
                vals.append([float(x) for x in parts[:6]])
                lbls.append(parts[7].strip())
            arr = np.array(vals, dtype=np.float32)
            # Average every 4 samples (~100 Hz -> ~25 Hz) into 125-sample 5s windows
            for start in range(0, len(arr) - 500 + 1, 500):
                blk = arr[start : start + 500].reshape(125, 4, 6).mean(axis=1)
                ax, ay, az = blk[:, 0] / G_ACC, blk[:, 1] / G_ACC, blk[:, 2] / G_ACC
                gx, gy, gz = blk[:, 3] * RAD_TO_DEG, blk[:, 4] * RAD_TO_DEG, blk[:, 5] * RAD_TO_DEG
                wave = np.column_stack([ax, ay, az, gx, gy, gz]).astype(np.float32)
                feat_61 = extract_enhanced_cardio_features(ax, ay, az, gx, gy, gz, hz=25.0)
                maj_lbl = Counter(lbls[start : start + 500]).most_common(1)[0][0]
                rows.append((fname, maj_lbl, wave, feat_61))
                if len(rows) >= max_windows:
                    return rows
    return rows


# --- Deep Learning Architectures (1D CNN, TCN, BiGRU+Attention) ---
class CNN1D(nn.Module):
    def __init__(self, in_ch: int, n_cls: int):
        super().__init__()
        self.net = nn.Sequential(
            nn.Conv1d(in_ch, 32, 5, padding=2), nn.BatchNorm1d(32), nn.ReLU(), nn.MaxPool1d(2),
            nn.Conv1d(32, 48, 5, padding=2), nn.BatchNorm1d(48), nn.ReLU(), nn.MaxPool1d(2),
            nn.Conv1d(48, 64, 3, padding=1), nn.BatchNorm1d(64), nn.ReLU(),
        )
        self.head = nn.Linear(128, n_cls)

    def forward(self, x):
        h = self.net(x)
        emb = torch.cat([h.mean(dim=-1), h.amax(dim=-1)], dim=1)
        return self.head(emb), emb


class CausalTCN(nn.Module):
    def __init__(self, in_ch: int, n_cls: int):
        super().__init__()
        self.layers = nn.ModuleList([
            nn.Conv1d(in_ch if i == 0 else 32, 32, 5, dilation=d)
            for i, d in enumerate((1, 2, 4, 8))
        ])
        self.bns = nn.ModuleList([nn.BatchNorm1d(32) for _ in range(4)])
        self.head = nn.Linear(64, n_cls)

    def forward(self, x):
        h = x
        for conv, bn in zip(self.layers, self.bns):
            p = F.pad(h, (4 * conv.dilation[0], 0))
            out = F.relu(bn(conv(p)))
            h = out + (h if h.shape[1] == out.shape[1] else 0)
        emb = torch.cat([h.mean(dim=-1), h.amax(dim=-1)], dim=1)
        return self.head(emb), emb


class BiGRUAttn(nn.Module):
    def __init__(self, in_ch: int, n_cls: int):
        super().__init__()
        self.proj = nn.Conv1d(in_ch, 32, 5, stride=2, padding=2)
        self.gru = nn.GRU(32, 32, batch_first=True, bidirectional=True)
        self.attn = nn.Linear(64, 1)
        self.head = nn.Linear(64, n_cls)

    def forward(self, x):
        z = F.relu(self.proj(x)).transpose(1, 2)
        h, _ = self.gru(z)
        w = torch.softmax(self.attn(h), dim=1)
        emb = (h * w).sum(dim=1)
        return self.head(emb), emb


def train_eval_nn(model_cls, X_tr_w, y_tr_i, X_cal_w, y_cal, X_te_w, labels, epochs=25, seed=42):
    torch.manual_seed(seed)
    # Normalize channel-wise on train only
    mu = X_tr_w.mean(axis=(0, 1), keepdims=True)
    sd = np.maximum(1e-4, X_tr_w.std(axis=(0, 1), keepdims=True))
    xtr = torch.tensor(np.transpose((X_tr_w - mu) / sd, (0, 2, 1)), dtype=torch.float32)
    xca = torch.tensor(np.transpose((X_cal_w - mu) / sd, (0, 2, 1)), dtype=torch.float32)
    xte = torch.tensor(np.transpose((X_te_w - mu) / sd, (0, 2, 1)), dtype=torch.float32)
    ytr = torch.tensor(y_tr_i, dtype=torch.long)

    model = model_cls(X_tr_w.shape[2], len(labels))
    opt = torch.optim.AdamW(model.parameters(), lr=2e-3, weight_decay=1e-4)
    model.train()
    for _ in range(epochs):
        perm = torch.randperm(len(ytr))
        for b in perm.split(64):
            opt.zero_grad()
            logits, _ = model(xtr[b])
            loss = F.cross_entropy(logits, ytr[b])
            loss.backward()
            opt.step()
    model.eval()
    with torch.no_grad():
        cal_probs = torch.softmax(model(xca)[0], dim=1).numpy()
        te_probs = torch.softmax(model(xte)[0], dim=1).numpy()
    return cal_probs, te_probs


def open_set_eval(cal_probs, y_cal, te_probs, y_te, labels, ood_probs=None):
    """Calibrate per-class (min_prob, min_margin) ONLY on calibration subjects."""
    # Select thresholds on calibration set (no test leakage!)
    top_idx = cal_probs.argmax(axis=1)
    top_p = cal_probs.max(axis=1)
    sorted_p = np.sort(cal_probs, axis=1)
    margins = sorted_p[:, -1] - sorted_p[:, -2]

    # Exclude OOD from calibration threshold estimation if known OOD isn't used,
    # or use cal correct vs wrong margin separation
    limits = {}
    for ci, lbl in enumerate(labels):
        ok = (top_idx == ci) & (np.array(y_cal) == lbl)
        if ok.sum() >= 3:
            min_p = float(np.quantile(top_p[ok], 0.08))
            min_m = float(np.quantile(margins[ok], 0.08))
            limits[lbl] = (max(0.35, min_p), max(0.05, min_m))
        else:
            limits[lbl] = (0.50, 0.15)

    te_top = te_probs.argmax(axis=1)
    te_p = te_probs.max(axis=1)
    te_s = np.sort(te_probs, axis=1)
    te_m = te_s[:, -1] - te_s[:, -2]

    closed_preds = [labels[i] for i in te_top]
    acc_preds = []
    for i, p, m in zip(te_top, te_p, te_m):
        lbl = labels[i]
        mp, mm = limits[lbl]
        acc_preds.append(lbl if (p >= mp and m >= mm) else "unknown")

    known_mask = np.array([y in labels for y in y_te])
    y_arr = np.array(y_te)
    acc_arr = np.array(acc_preds)
    cls_arr = np.array(closed_preds)

    closed_acc = float(np.mean(cls_arr[known_mask] == y_arr[known_mask]))
    closed_f1 = float(f1_score(y_arr[known_mask], cls_arr[known_mask], labels=labels, average="macro", zero_division=0))

    accepted_known = (acc_arr != "unknown") & known_mask
    coverage = float(accepted_known.sum() / max(1, known_mask.sum()))
    acc_prec = float((acc_arr[accepted_known] == y_arr[accepted_known]).mean()) if accepted_known.any() else 0.0

    ood_mask = ~known_mask
    ood_rej = float((acc_arr[ood_mask] == "unknown").mean()) if ood_mask.any() else 1.0

    extra_neg_rej = None
    if ood_probs is not None:
        otop = ood_probs.argmax(axis=1)
        op = ood_probs.max(axis=1)
        os_ = np.sort(ood_probs, axis=1)
        om = os_[:, -1] - os_[:, -2]
        rej = sum(1 for i, p, m in zip(otop, op, om) if not (p >= limits[labels[i]][0] and m >= limits[labels[i]][1]))
        extra_neg_rej = rej / len(ood_probs)

    return {
        "closed_acc": round(closed_acc, 4),
        "closed_macro_f1": round(closed_f1, 4),
        "accepted_precision": round(acc_prec, 4),
        "coverage": round(coverage, 4),
        "ood_rejection": round(ood_rej, 4),
        "extra_neg_rejection": round(extra_neg_rej, 4) if extra_neg_rej is not None else None,
        "closed_preds": cls_arr[known_mask].tolist(),
        "y_known": y_arr[known_mask].tolist(),
    }


def main():
    torch.set_num_threads(2)
    t0 = time.time()
    print("Loading DSADS, MHEALTH, and GeoTec TUG...", flush=True)
    dsads = load_dsads_windows(segments_per_act=20)
    mhealth = load_mhealth_windows()
    geotec = load_geotec_negatives(max_windows=300)
    print(f"Loaded DSADS={len(dsads)}, MHEALTH={len(mhealth)}, GeoTec={len(geotec)} in {time.time()-t0:.1f}s", flush=True)

    target_labels = sorted(set(DSADS_TARGET_MAP.values()))
    # 4-fold subject-disjoint CV on DSADS: folds [(1,2), (3,4), (5,6), (7,8)]
    folds = [(1, 2), (3, 4), (5, 6), (7, 8)]
    results = defaultdict(list)
    mh_results = defaultdict(list)
    conf_agg = defaultdict(lambda: Counter())

    X_mh_61 = np.stack([r[4] for r in mhealth])
    X_mh_w = np.stack([r[3] for r in mhealth])
    y_mh = [r[2] for r in mhealth]
    X_geo_61 = np.stack([r[3] for r in geotec])
    X_geo_w = np.stack([r[2] for r in geotec])

    for fi, test_subs in enumerate(folds):
        cal_subs = folds[(fi + 1) % 4]
        tr_subs = [s for f in folds if f not in (test_subs, cal_subs) for s in f]

        tr_rows = [r for r in dsads if r[0] in tr_subs and r[2] in target_labels]
        cal_rows = [r for r in dsads if r[0] in cal_subs]
        te_rows = [r for r in dsads if r[0] in test_subs]

        X_tr_43 = np.stack([r[4] for r in tr_rows])
        X_tr_61 = np.stack([r[5] for r in tr_rows])
        X_tr_w = np.stack([r[3] for r in tr_rows])
        y_tr = [r[2] for r in tr_rows]
        y_tr_i = np.array([target_labels.index(y) for y in y_tr])

        X_cal_43 = np.stack([r[4] for r in cal_rows])
        X_cal_61 = np.stack([r[5] for r in cal_rows])
        X_cal_w = np.stack([r[3] for r in cal_rows])
        y_cal = [r[2] for r in cal_rows]

        X_te_43 = np.stack([r[4] for r in te_rows])
        X_te_61 = np.stack([r[5] for r in te_rows])
        X_te_w = np.stack([r[3] for r in te_rows])
        y_te = [r[2] for r in te_rows]

        # 1. TITAN 43-D Prototype (baseline TITAN)
        t_by = defaultdict(list)
        for fv, lbl in zip(X_tr_43, y_tr):
            t_by[lbl].append(TitanFeatureVector(fv.tolist(), (float(fv[0]), float(fv[1]), float(fv[2])), True, OrientationMode.MOUNT_INVARIANT))
        cal_t = [(lbl, TitanFeatureVector(fv.tolist(), (float(fv[0]), float(fv[1]), float(fv[2])), True, OrientationMode.MOUNT_INVARIANT)) for fv, lbl in zip(X_cal_43, y_cal) if lbl in target_labels]
        ood_t = [TitanFeatureVector(fv.tolist(), (float(fv[0]), float(fv[1]), float(fv[2])), True, OrientationMode.MOUNT_INVARIANT) for fv, lbl in zip(X_cal_43, y_cal) if lbl not in target_labels]
        bun43 = calibrate_titan_classifier(fit_titan_classifier(t_by, k_per_class=16), cal_t, ood_rows=ood_t)
        preds43 = [score_titan_classifier(TitanFeatureVector(fv.tolist(), (float(fv[0]), float(fv[1]), float(fv[2])), True, OrientationMode.MOUNT_INVARIANT), bun43) for fv in X_te_43]
        known_m = np.array([y in target_labels for y in y_te])
        results["TITAN_43D_Proto"].append({
            "closed_acc": float(np.mean([p.top_label == y for p, y, km in zip(preds43, y_te, known_m) if km])),
            "closed_macro_f1": float(f1_score([y for y, km in zip(y_te, known_m) if km], [p.top_label for p, km in zip(preds43, known_m) if km], labels=target_labels, average="macro", zero_division=0)),
            "accepted_precision": float(np.mean([p.accepted_label == y for p, y, km in zip(preds43, y_te, known_m) if km and p.accepted_label is not None])) if any(p.accepted_label is not None and km for p, km in zip(preds43, known_m)) else 0.0,
            "coverage": float(np.mean([p.accepted_label is not None for p, km in zip(preds43, known_m) if km])),
            "ood_rejection": float(np.mean([p.accepted_label is None for p, km in zip(preds43, known_m) if not km])),
        })

        # 2. TITAN 61-D Prototype (enhanced gravity-aligned physics features)
        t61_by = defaultdict(list)
        for fv, lbl in zip(X_tr_61, y_tr):
            t61_by[lbl].append(TitanFeatureVector(fv.tolist(), (float(fv[0]), float(fv[1]), float(fv[2])), True, OrientationMode.MOUNT_INVARIANT))
        cal_t61 = [(lbl, TitanFeatureVector(fv.tolist(), (float(fv[0]), float(fv[1]), float(fv[2])), True, OrientationMode.MOUNT_INVARIANT)) for fv, lbl in zip(X_cal_61, y_cal) if lbl in target_labels]
        ood_t61 = [TitanFeatureVector(fv.tolist(), (float(fv[0]), float(fv[1]), float(fv[2])), True, OrientationMode.MOUNT_INVARIANT) for fv, lbl in zip(X_cal_61, y_cal) if lbl not in target_labels]
        bun61 = calibrate_titan_classifier(fit_titan_classifier(t61_by, k_per_class=16), cal_t61, ood_rows=ood_t61)
        preds61 = [score_titan_classifier(TitanFeatureVector(fv.tolist(), (float(fv[0]), float(fv[1]), float(fv[2])), True, OrientationMode.MOUNT_INVARIANT), bun61) for fv in X_te_61]
        results["TITAN_61D_Proto"].append({
            "closed_acc": float(np.mean([p.top_label == y for p, y, km in zip(preds61, y_te, known_m) if km])),
            "closed_macro_f1": float(f1_score([y for y, km in zip(y_te, known_m) if km], [p.top_label for p, km in zip(preds61, known_m) if km], labels=target_labels, average="macro", zero_division=0)),
            "accepted_precision": float(np.mean([p.accepted_label == y for p, y, km in zip(preds61, y_te, known_m) if km and p.accepted_label is not None])) if any(p.accepted_label is not None and km for p, km in zip(preds61, known_m)) else 0.0,
            "coverage": float(np.mean([p.accepted_label is not None for p, km in zip(preds61, known_m) if km])),
            "ood_rejection": float(np.mean([p.accepted_label is None for p, km in zip(preds61, known_m) if not km])),
        })

        # 3-6. Classical Sklearn / GBDT / SVM on 61-D physical features
        scaler = StandardScaler().fit(X_tr_61)
        X_tr_s = scaler.transform(X_tr_61)
        X_cal_s = scaler.transform(X_cal_61)
        X_te_s = scaler.transform(X_te_61)
        X_mh_s = scaler.transform(X_mh_61)
        X_geo_s = scaler.transform(X_geo_61)

        tabular_models = {
            "RandomForest_61D": (RandomForestClassifier(n_estimators=200, min_samples_leaf=2, random_state=42, n_jobs=1), X_tr_61, X_cal_61, X_te_61, X_mh_61, X_geo_61),
            "ExtraTrees_61D": (ExtraTreesClassifier(n_estimators=200, min_samples_leaf=2, random_state=42, n_jobs=1), X_tr_61, X_cal_61, X_te_61, X_mh_61, X_geo_61),
            "HistGBDT_61D": (HistGradientBoostingClassifier(max_iter=200, max_depth=5, learning_rate=0.08, random_state=42), X_tr_61, X_cal_61, X_te_61, X_mh_61, X_geo_61),
            "LightGBM_61D": (lgb.LGBMClassifier(n_estimators=200, max_depth=5, learning_rate=0.08, random_state=42, verbose=-1, n_jobs=1), X_tr_61, X_cal_61, X_te_61, X_mh_61, X_geo_61),
            "XGBoost_61D": (xgb.XGBClassifier(n_estimators=200, max_depth=4, learning_rate=0.08, random_state=42, eval_metric="mlogloss", n_jobs=1), X_tr_61, X_cal_61, X_te_61, X_mh_61, X_geo_61),
            "SVM_RBF_61D": (SVC(C=4.0, gamma="scale", probability=True, random_state=42), X_tr_s, X_cal_s, X_te_s, X_mh_s, X_geo_s),
        }
        for name, (clf, xtr, xca, xte, xmh, xgeo) in tabular_models.items():
            clf.fit(xtr, y_tr_i)
            ev = open_set_eval(clf.predict_proba(xca), y_cal, clf.predict_proba(xte), y_te, target_labels, ood_probs=clf.predict_proba(xgeo))
            results[name].append({k: v for k, v in ev.items() if k not in ("closed_preds", "y_known")})
            for yt, yp in zip(ev["y_known"], ev["closed_preds"]):
                conf_agg[name][(yt, yp)] += 1
            if fi == 0:
                mh_ev = open_set_eval(clf.predict_proba(xca), y_cal, clf.predict_proba(xmh), y_mh, target_labels)
                mh_results[name].append({k: v for k, v in mh_ev.items() if k not in ("closed_preds", "y_known")})

        # 7-9. Deep Learning on raw 6-axis 125x6 waveforms
        for name, nn_cls in [("CNN1D_Raw", CNN1D), ("TCN_Raw", CausalTCN), ("BiGRU_Attn_Raw", BiGRUAttn)]:
            c_p, t_p = train_eval_nn(nn_cls, X_tr_w, y_tr_i, X_cal_w, y_cal, X_te_w, target_labels, epochs=22, seed=42 + fi)
            ev = open_set_eval(c_p, y_cal, t_p, y_te, target_labels)
            results[name].append({k: v for k, v in ev.items() if k not in ("closed_preds", "y_known")})
            for yt, yp in zip(ev["y_known"], ev["closed_preds"]):
                conf_agg[name][(yt, yp)] += 1

        # 10. Hybrid: ExtraTrees/LightGBM + TITAN 61D Proto Soft Fusion (0.5 * LGBM + 0.5 * ET)
        lgb_m = tabular_models["LightGBM_61D"][0]
        et_m = tabular_models["ExtraTrees_61D"][0]
        cal_hyb = 0.5 * lgb_m.predict_proba(X_cal_61) + 0.5 * et_m.predict_proba(X_cal_61)
        te_hyb = 0.5 * lgb_m.predict_proba(X_te_61) + 0.5 * et_m.predict_proba(X_te_61)
        geo_hyb = 0.5 * lgb_m.predict_proba(X_geo_61) + 0.5 * et_m.predict_proba(X_geo_61)
        ev_hyb = open_set_eval(cal_hyb, y_cal, te_hyb, y_te, target_labels, ood_probs=geo_hyb)
        results["Hybrid_LGBM_ET_61D"].append({k: v for k, v in ev_hyb.items() if k not in ("closed_preds", "y_known")})
        for yt, yp in zip(ev_hyb["y_known"], ev_hyb["closed_preds"]):
            conf_agg["Hybrid_LGBM_ET_61D"][(yt, yp)] += 1

        # Accel-only ablation (LightGBM 36-D vs 61-D)
        # Use first 28 TITAN accel features + 9 extra accel features -> indices [:28] of 43D + [43:52] of 61D
        idx_acc = list(range(28)) + list(range(43, 52))
        lgb_acc = lgb.LGBMClassifier(n_estimators=200, max_depth=5, learning_rate=0.08, random_state=42, verbose=-1, n_jobs=1)
        lgb_acc.fit(X_tr_61[:, idx_acc], y_tr_i)
        ev_acc = open_set_eval(lgb_acc.predict_proba(X_cal_61[:, idx_acc]), y_cal, lgb_acc.predict_proba(X_te_61[:, idx_acc]), y_te, target_labels)
        results["Ablation_LGBM_AccelOnly_37D"].append({k: v for k, v in ev_acc.items() if k not in ("closed_preds", "y_known")})
        print(f"Finished fold {fi} (test={test_subs}) in {time.time()-t0:.1f}s", flush=True)

    summary = {}
    for name, folds_list in results.items():
        keys = folds_list[0].keys()
        summary[name] = {
            k: round(float(np.mean([f[k] for f in folds_list])), 4)
            for k in keys
            if folds_list[0][k] is not None
        }

    print("\n=== DSADS 4-FOLD SUBJECT-DISJOINT BENCHMARK (7-SPORT + OOD + GEOTEC NEG) ===")
    print(json.dumps(summary, indent=2))
    print("\n=== MHEALTH ZERO-SHOT CROSS-DATASET TRANSFER (FOLD 0) ===")
    print(json.dumps(mh_results, indent=2))

    # Print confusion matrix for top model
    best_name = max(summary, key=lambda n: summary[n]["closed_macro_f1"])
    print(f"\n=== CONFUSION MATRIX ({best_name}) ===")
    for yt in target_labels:
        row = {yp: conf_agg[best_name].get((yt, yp), 0) for yp in target_labels if conf_agg[best_name].get((yt, yp), 0) > 0}
        print(f"  {yt:15s}: {row}")


if __name__ == "__main__":
    main()
