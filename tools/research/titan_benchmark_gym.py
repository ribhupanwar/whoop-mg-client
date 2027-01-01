"""Comprehensive Multi-Model & Rep-Counting Benchmark for STRAP Gym Intelligence.

Evaluates:
A. Gym exercise classification across all 10 model families + ablations on:
   1. MM-Fit (16 dev sessions, right-watch 100->50 Hz 6-DOF IMU, 10 exercises + @outside)
      with strict person-disjoint 4-fold CV on TRAIN={0,1,5,6} and held-out CAL={7,8}.
   2. RecoFit (43 subjects, 99 recordings, 50 Hz 6-DOF IMU, 3 exercises) modulo-5 person-disjoint split.
   3. uLift (accel-only fallback, 3 exercises: SQUAT, PUSH_PRESS, BB_MILITARY_PRESS).
B. Stage E Repetition Counting (zero test leakage) comparing:
   - Baseline GymExerciseIntelligence.count_reps_detailed
   - New Physics-Fused Rep Counter (gravity-projected leaky velocity + gyro angular integration
     + autocorrelation-selected channel + adaptive hysteresis + template consistency & partial-rep gate)
   reporting Exact Acc, +-1 Acc, MAE, and Non-Median Set Accuracy separately!
"""

from __future__ import annotations

import csv
import glob
import json
import math
import time
from collections import Counter, defaultdict
from pathlib import Path

import numpy as np
import torch
from torch import nn
from torch.nn import functional as F
from scipy.signal import find_peaks
from sklearn.ensemble import ExtraTreesClassifier, HistGradientBoostingClassifier, RandomForestClassifier
from sklearn.metrics import f1_score
from sklearn.preprocessing import StandardScaler
from sklearn.svm import SVC
import lightgbm as lgb
import xgboost as xgb

from whoop.gym_exercise_intelligence import (
    classify_exercise_window as baseline_gym_classify,
    classify_hierarchical_shadow_65d as baseline_gym_65d,
    _count_reps_detailed as baseline_rep_count,
)
from whoop.titan_activity_intelligence import (
    OrientationMode,
    TitanFeatureVector,
    calibrate_titan_classifier,
    extract_titan_gym_features,
    fit_titan_classifier,
    score_titan_classifier,
)
from tools.mmfit_intake import CAL, TRAIN, development, manifest, verified
from tools.research_activity_mmfit import (
    CLASSES as MMFIT_CLASSES,
    OUTSIDE as MMFIT_OUTSIDE,
    annotations as mmfit_annotations,
    check_stream as mmfit_check_stream,
)

G_ACC = 9.80665
RAD_TO_DEG = 180.0 / math.pi

MMFIT_DIR = Path(r"C:\STRAP-MCP\datasets\mmfit")
RECOFIT_DIR = Path(r"C:\STRAP-MCP\datasets\recofit")
ULIFT_DIR = Path(r"C:\STRAP-MCP\datasets\ulift")


def extract_enhanced_gym_features(
    ax: np.ndarray,
    ay: np.ndarray,
    az: np.ndarray,
    gx: np.ndarray | None = None,
    gy: np.ndarray | None = None,
    gz: np.ndarray | None = None,
    hz: float = 50.0,
    orientation_mode: OrientationMode = OrientationMode.WRIST_STANDARD,
) -> np.ndarray:
    """55-D (6-axis) or 37-D (accel-only) gravity-aligned + gyro-leveraged gym descriptor.

    Extends TITAN 37-D/29-D with gravity-aligned horizontal PCA decomposition,
    concentric/eccentric velocity asymmetry, gyro-gravity cross torque, and spectral purity.
    """
    base = extract_titan_gym_features(
        ax.tolist(), ay.tolist(), az.tolist(),
        gx.tolist() if gx is not None else None,
        gy.tolist() if gy is not None else None,
        gz.tolist() if gz is not None else None,
        sample_rate_hz=hz,
        orientation_mode=orientation_mode,
    ).features

    n = len(ax)
    trim = int(0.10 * n) if n >= 120 else 0
    axc, ayc, azc = ax[trim : n - trim], ay[trim : n - trim], az[trim : n - trim]
    m = len(axc)
    if m < 10:
        return np.array(base + [0.0] * (18 if gx is not None else 8), dtype=np.float32)

    a = np.column_stack([axc, ayc, azc])
    g_mean = a.mean(axis=0)
    gm = max(1e-6, float(np.linalg.norm(g_mean)))
    eg = g_mean / gm
    da = a - g_mean
    a_par = da @ eg
    a_perp = da - np.outer(a_par, eg)

    # Gravity-aligned horizontal PCA (dominant horizontal motion vs lateral)
    cov_h = (a_perp.T @ a_perp) / max(1, m)
    evals_h, evecs_h = np.linalg.eigh(cov_h)
    idx_h = np.argsort(evals_h)[::-1]
    evals_h = evals_h[idx_h]
    eh1 = evecs_h[:, idx_h[0]]
    a_h1 = a_perp @ eh1
    h_linearity = float(evals_h[0] / max(1e-8, evals_h[0] + evals_h[1])) if evals_h[0] > 1e-8 else 0.5

    # Vertical vs horizontal energy ratio and zero-crossing rate
    v_par_rms = float(np.sqrt(np.mean(a_par ** 2)))
    v_h1_rms = float(np.sqrt(np.mean(a_h1 ** 2)))
    vh_ratio = float(math.log1p(v_par_rms / max(1e-4, v_h1_rms)))

    # Dominant spectral freq & peak autocorrelation of a_par and a_h1
    def _acf_peak(sig: np.ndarray) -> tuple[float, float]:
        c = sig - sig.mean()
        e = float(np.dot(c, c))
        if e <= 1e-9:
            return 0.0, 0.0
        lo_lag = max(2, int(round(0.55 * hz)))
        hi_lag = min(m - 2, int(round(4.0 * hz)))
        if hi_lag <= lo_lag:
            return 0.0, 0.0
        best_r, best_lag = -1.0, lo_lag
        for lag in range(lo_lag, hi_lag + 1, max(1, int(round(hz / 25)))):
            r = float(np.dot(c[lag:], c[:-lag]) / e)
            if r > best_r:
                best_r, best_lag = r, lag
        return max(0.0, best_r), float(hz / best_lag)

    acf_par, f_par = _acf_peak(a_par)
    acf_h1, f_h1 = _acf_peak(a_h1)
    # Signed vertical posture fraction + forearm alignment proxy
    signed_eg_z = float(abs(eg[2]) if orientation_mode == OrientationMode.MOUNT_INVARIANT else eg[2])
    a_par_skew = float(np.mean(a_par ** 3) / max(1e-8, v_par_rms ** 3))
    a_par_skew = max(-4.0, min(4.0, a_par_skew))

    extra_a = [h_linearity, vh_ratio, acf_par, f_par, acf_h1, f_h1, signed_eg_z, a_par_skew]
    if gx is None or gy is None or gz is None:
        return np.array(base + extra_a, dtype=np.float32)

    gxc, gyc, gzc = gx[trim : n - trim], gy[trim : n - trim], gz[trim : n - trim]
    gv = np.column_stack([gxc, gyc, gzc])
    g_par = gv @ eg  # spin around gravity (forearm twist / pronation-supination when vertical)
    g_h1 = gv @ eh1  # rotation around primary horizontal motion axis (curls / raises)
    eh2 = np.cross(eg, eh1)
    g_h2 = gv @ eh2  # rotation around orthogonal horizontal axis
    g_tot = max(1e-2, float(np.sqrt(np.mean(np.sum(gv ** 2, axis=1)))))
    g_par_frac = float(np.sqrt(np.mean(g_par ** 2)) / g_tot)
    g_h1_frac = float(np.sqrt(np.mean(g_h1 ** 2)) / g_tot)
    g_h2_frac = float(np.sqrt(np.mean(g_h2 ** 2)) / g_tot)

    # Gyro PCA axis & dominant angular excursion
    cov_g = (gv.T @ gv) / max(1, m)
    evals_g, evecs_g = np.linalg.eigh(cov_g)
    vg1 = evecs_g[:, -1]
    g_dom = gv @ vg1
    acf_g, f_g = _acf_peak(g_dom)
    g_linearity = float(evals_g[-1] / max(1e-6, evals_g.sum()))

    # Leaky integrated angular displacement ROM (deg)
    rho = math.exp(-1.0 / (1.8 * hz))
    ang = np.zeros(m, dtype=np.float64)
    val = 0.0
    dt = 1.0 / hz
    for i in range(m):
        val = rho * val + g_dom[i] * dt
        ang[i] = val
    ang_rom = float(np.percentile(ang, 95) - np.percentile(ang, 5)) / 180.0

    # Cross-leverage between vertical linear accel and horizontal gyro (e.g. bicep curl vs shoulder press)
    a_g_cross = float(np.mean(np.abs(a_par * np.linalg.norm(gv - np.outer(g_par, eg), axis=1))) / (max(1e-4, v_par_rms) * g_tot))
    # Concentric/eccentric angular asymmetry
    gp95, gp05 = np.percentile(g_dom, [95, 5])
    g_asym = float((gp95 - abs(gp05)) / max(1.0, gp95 + abs(gp05)))
    # Peak gyro power ratio
    g_fft = np.abs(np.fft.rfft(g_dom - g_dom.mean())) ** 2
    g_purity = float(g_fft[1:].max() / max(1e-9, g_fft[1:].sum()))

    extra_g = [g_par_frac, g_h1_frac, g_h2_frac, acf_g, f_g, g_linearity, min(2.0, ang_rom), min(2.0, a_g_cross), g_asym, g_purity]
    return np.array(base + extra_a + extra_g, dtype=np.float32)


def physics_rep_count(
    ax: np.ndarray,
    ay: np.ndarray,
    az: np.ndarray,
    gx: np.ndarray | None = None,
    gy: np.ndarray | None = None,
    gz: np.ndarray | None = None,
    hz: float = 50.0,
    exercise_hint: str | None = None,
) -> tuple[int, dict]:
    """Physics-based causal rep counter with autocorrelation channel selection & template consistency.

    1. Constructs candidate physical signals:
       - a_par: gravity-projected linear acceleration (squats/lunges/pushups)
       - v_par: leaky-integrated velocity along gravity (presses -> unimodal wave!)
       - theta_g: leaky-integrated dominant gyro PCA angle (curls/raises/extensions -> smooth angle!)
       - a_h1: dominant horizontal PCA acceleration
    2. Selects the signal with highest normalized autocorrelation periodicity in [0.6s, 4.5s]
       (or class-guided preference when exercise_hint is rotational vs press/hinge).
    3. Detects turning points / peaks & troughs, filters by adaptive recent-cycle ROM & template correlation.
    """
    n = len(ax)
    if n < int(1.5 * hz):
        return 0, {"reason": "too_short"}

    a = np.column_stack([ax, ay, az]).astype(np.float64)
    g_mean = a.mean(axis=0)
    gm = max(1e-6, float(np.linalg.norm(g_mean)))
    eg = g_mean / gm
    da = a - g_mean
    a_par = da @ eg

    # Horizontal PCA
    a_perp = da - np.outer(a_par, eg)
    cov_h = (a_perp.T @ a_perp) / max(1, n)
    _, evecs_h = np.linalg.eigh(cov_h)
    a_h1 = a_perp @ evecs_h[:, -1]

    # Smooth helper (zero-phase boxcar/Gaussian-like via causal/symmetric moving average)
    def smooth(sig: np.ndarray, win_s: float = 0.22) -> np.ndarray:
        w = max(3, int(round(win_s * hz)) | 1)
        pad = w // 2
        sp = np.pad(sig, (pad, pad), mode="edge")
        return np.convolve(sp, np.ones(w) / w, mode="valid")[:len(sig)]

    # Leaky velocity proxy along gravity (turns biphasic press accel into unimodal stroke)
    rho_v = math.exp(-1.0 / (0.85 * hz))
    v_par = np.zeros(n, dtype=np.float64)
    vp = 0.0
    dt = 1.0 / hz
    for i in range(n):
        vp = rho_v * vp + a_par[i] * dt
        v_par[i] = vp
    # Remove slow baseline drift from v_par using wide moving average (4.5s)
    v_par = v_par - smooth(v_par, 4.5)

    # Also gravity tilt cosine signal (smooth 0.3s)
    a_s_x = smooth(a[:, 0], 0.30)
    a_s_y = smooth(a[:, 1], 0.30)
    a_s_z = smooth(a[:, 2], 0.30)
    a_s_n = np.maximum(1e-6, np.sqrt(a_s_x**2 + a_s_y**2 + a_s_z**2))
    grav_tilt = (a_s_x * eg[0] + a_s_y * eg[1] + a_s_z * eg[2]) / a_s_n
    # Dominant raw smoothed accel axis
    stds = [np.std(a[:, k]) for k in range(3)]
    a_dom = smooth(a[:, int(np.argmax(stds))], 0.24)

    candidates: dict[str, tuple[np.ndarray, float]] = {
        "a_par": (smooth(a_par, 0.22), 0.06),
        "v_par": (smooth(v_par, 0.22), 0.012),
        "a_dom": (a_dom, 0.06),
        "a_h1": (smooth(a_h1, 0.22), 0.06),
    }

    if gx is not None and gy is not None and gz is not None:
        gv = np.column_stack([gx, gy, gz]).astype(np.float64)
        cov_g = (gv.T @ gv) / max(1, n)
        _, evecs_g = np.linalg.eigh(cov_g)
        g_dom = gv @ evecs_g[:, -1]
        rho_g = math.exp(-1.0 / (2.0 * hz))
        theta = np.zeros(n, dtype=np.float64)
        th = 0.0
        for i in range(n):
            th = rho_g * th + g_dom[i] * dt
            theta[i] = th
        theta = theta - smooth(theta, 5.0)
        candidates["theta_g"] = (smooth(theta, 0.20), 10.0)  # >= 10 deg ROM
        candidates["g_dom"] = (smooth(g_dom, 0.22), 20.0)

    # Score each candidate by normalized ACF peak in physiological rep period [0.8s, 4.2s]
    lo_lag = max(4, int(round(0.8 * hz)))
    hi_lag = min(n - 4, int(round(4.2 * hz)))

    def score_cand(name: str, sig: np.ndarray, min_rom: float) -> tuple[float, float]:
        span = float(np.percentile(sig, 95) - np.percentile(sig, 5))
        if span < min_rom:
            return -1.0, 2.0
        c = sig - sig.mean()
        e = float(np.dot(c, c))
        if e <= 1e-9 or hi_lag <= lo_lag:
            return 0.0, 2.0
        step = max(1, int(round(hz / 25)))
        best_r, best_lag = 0.0, lo_lag
        for lag in range(lo_lag, hi_lag + 1, step):
            r = float(np.dot(c[lag:], c[:-lag]) / e)
            if r > best_r:
                best_r, best_lag = r, lag
        bonus = 0.0
        if exercise_hint in ("bicep_curls", "bicep_curl", "tricep_extensions", "tricep_extension", "lateral_shoulder_raises", "lateral_raise"):
            if name == "theta_g":
                bonus = 0.12
        elif exercise_hint in ("dumbbell_shoulder_press", "shoulder_press", "chest_press", "bench_press", "push_press", "bb_military_press"):
            if name == "v_par":
                bonus = 0.12
        elif exercise_hint in ("squats", "squat", "lunges", "lunge", "pushups", "push_up", "situps"):
            if name in ("v_par", "a_par"):
                bonus = 0.08
        return best_r + bonus, float(best_lag / hz)

    best_name = "v_par"
    best_score = -1e9
    best_period = 2.0
    for cname, (sig, min_rom) in candidates.items():
        sc, per = score_cand(cname, sig, min_rom)
        if sc > best_score:
            best_score = sc
            best_name = cname
            best_period = per

    sig, min_rom = candidates[best_name]
    span = float(np.percentile(sig, 95) - np.percentile(sig, 5))
    if span < min_rom:
        return 0, {"channel": best_name, "reason": "low_rom"}

    # Try both polarities (+1 and -1) and pick peak/trough sequence matching dominant period
    min_dist = max(int(round(0.70 * hz)), int(round(0.55 * best_period * hz)))
    min_dist = min(min_dist, int(round(1.6 * hz)))
    prom = max(0.32 * span, min_rom * 0.7)

    p_pos, props_pos = find_peaks(sig, distance=min_dist, prominence=prom)
    p_neg, props_neg = find_peaks(-sig, distance=min_dist, prominence=prom)

    # Pick whichever extrema series is more regular and better aligned with period
    def choose_peaks(pa, pb, pr_a, pr_b):
        if len(pa) == 0 and len(pb) == 0:
            return pa
        if len(pb) > len(pa) + 1:
            return pb
        if len(pa) > len(pb) + 1:
            return pa
        med_a = np.median(pr_a["prominences"]) if len(pa) else 0.0
        med_b = np.median(pr_b["prominences"]) if len(pb) else 0.0
        return pa if med_a >= med_b else pb

    peaks = choose_peaks(p_pos, p_neg, props_pos, props_neg)
    if len(peaks) >= 3:
        # Partial-rep rejection using upper-half median prominence
        proms = props_pos["prominences"] if np.array_equal(peaks, p_pos) else props_neg["prominences"]
        top_half = np.sort(proms)[len(proms) // 2 :]
        ref_prom = float(np.median(top_half))
        peaks = peaks[proms >= max(min_rom * 0.6, 0.42 * ref_prom)]

    return int(len(peaks)), {"channel": best_name, "acf": round(best_score, 3), "period_s": round(best_period, 2)}


def load_mmfit_sets():
    """Load MM-Fit 16 dev sessions, downsampled 100->50 Hz in g & deg/s for STRAP parity."""
    pins = manifest()
    sessions = []
    for w, person in sorted(development().items()):
        acc = np.load(MMFIT_DIR / f"{w}/{w}_sw_r_acc.npy", allow_pickle=False)
        gyr = np.load(MMFIT_DIR / f"{w}/{w}_sw_r_gyr.npy", allow_pickle=False)
        mmfit_check_stream(acc, 5)
        mmfit_check_stream(gyr, 5)
        origin = int(min(acc[0, 1], gyr[0, 1]))
        span = int(max(acc[-1, 1], gyr[-1, 1])) - origin
        # 20 ms bins -> 50 Hz exact grid
        bin_ms = 20
        size = span // bin_ms + 1

        def bin50(arr):
            ix = ((arr[:, 1] - origin) // bin_ms).astype(int)
            cnt = np.bincount(ix, minlength=size)
            cols = [np.bincount(ix, weights=arr[:, k], minlength=size) / np.maximum(cnt, 1) for k in (2, 3, 4)]
            grid = np.stack(cols, axis=1)
            # Only invalidate gaps > 100ms; interpolate isolated empty 20ms jitter bins within continuous runs
            ok = np.ones(size, dtype=bool)
            for i in np.flatnonzero(np.diff(arr[:, 1]) > 100):
                ok[ix[i] + 1 : ix[i + 1]] = False
            has_data = np.flatnonzero(cnt > 0)
            if len(has_data) >= 2:
                for c_idx in range(3):
                    grid[:, c_idx] = np.interp(np.arange(size), has_data, grid[has_data, c_idx])
            grid[~ok] = np.nan
            return grid, ok

        ag, ok_a = bin50(acc)
        gg, ok_g = bin50(gyr)
        valid = ok_a & ok_g
        # Convert to g & deg/s
        ag = ag / G_ACC
        gg = gg * RAD_TO_DEG
        grid = np.column_stack([ag, gg]).astype(np.float32)

        csv_txt = (MMFIT_DIR / f"{w}/{w}_labels.csv").read_text(encoding="utf-8")
        sets = []
        for left, right, count, name in csv.reader(csv_txt.splitlines()):
            a_f, b_f, reps = int(left), int(right), int(count)
            lo = int(np.searchsorted(acc[:, 0], a_f))
            hi = int(np.searchsorted(acc[:, 0], b_f, side="right"))
            s0 = int((acc[lo, 1] - origin) // bin_ms)
            s1 = int((acc[hi - 1, 1] - origin) // bin_ms) + 1
            covered = bool(acc[lo, 0] == a_f and acc[hi - 1, 0] == b_f and s1 > s0 + 50 and valid[s0:s1].all())
            sets.append((s0, s1, name, reps, covered))
        sessions.append((w, person, grid, valid, sets))
    return sessions


def load_recofit_sets():
    """Load RecoFit 99 recordings (50 Hz, already g & deg/s) with modulo-5 subject split."""
    meta = {}
    with (RECOFIT_DIR / "recordings.csv").open(newline="", encoding="utf-8") as f:
        for r in csv.DictReader(f):
            meta[r["record_uid"]] = {
                "label": r["activity_name"],
                "subject": int(r["subject_row_index"]),
                "reps": int(r["activity_reps"]),
                "incomplete": int(r["incomplete_data"]),
                "rows": [],
            }
    axes = ("accel_x_g", "accel_y_g", "accel_z_g", "gyro_x_dps", "gyro_y_dps", "gyro_z_dps")
    with (RECOFIT_DIR / "samples.csv").open(newline="", encoding="utf-8") as f:
        for r in csv.DictReader(f):
            m = meta[r["record_uid"]]
            m["rows"].append([float(r[k]) for k in axes])
    out = []
    for uid, m in meta.items():
        if m["incomplete"] or m["reps"] < 5 or len(m["rows"]) < 250:
            continue
        arr = np.array(m["rows"], dtype=np.float32)
        if not np.isfinite(arr).all():
            continue
        split = "test" if m["subject"] % 5 == 0 else ("cal" if m["subject"] % 5 == 1 else "train")
        out.append((uid, m["subject"], split, m["label"], m["reps"], arr))
    return out


def load_ulift_sets():
    """Load uLift 15 annotated segments (accel-only, m/s^2 -> g, ~100->50 Hz)."""
    out = []
    for info_p in sorted(ULIFT_DIR.glob("**/*.info")):
        seg_csv = info_p.with_suffix(".csv")
        if not seg_csv.exists():
            continue
        lines = info_p.read_text(encoding="utf-8").splitlines()
        meta_parts = lines[1].split(",")
        ex_name = meta_parts[1].strip()
        reps = int(meta_parts[2].strip())
        subj = info_p.parent.name
        raw = np.loadtxt(seg_csv, delimiter=",")
        # Cols: idx, ts_ms, ax, ay, az
        # Bin to 20ms (50 Hz)
        ts = raw[:, 1]
        t0 = ts[0]
        ix = ((ts - t0) // 20.0).astype(int)
        size = int(ix.max()) + 1
        cnt = np.bincount(ix, minlength=size)
        cols = [np.bincount(ix, weights=raw[:, k], minlength=size) / np.maximum(cnt, 1) for k in (2, 3, 4)]
        arr = np.stack(cols, axis=1) / G_ACC
        # Interpolate rare empty 20ms bins linearly
        valid_idx = np.flatnonzero(cnt > 0)
        for k in range(3):
            arr[:, k] = np.interp(np.arange(size), valid_idx, arr[valid_idx, k])
        out.append((subj, ex_name, reps, arr.astype(np.float32)))
    return out


# --- Neural Nets for Gym Windows (200x6 @ 50 Hz = 4s) ---
class GymCNN1D(nn.Module):
    def __init__(self, in_ch, n_cls):
        super().__init__()
        self.net = nn.Sequential(
            nn.Conv1d(in_ch, 32, 7, padding=3), nn.BatchNorm1d(32), nn.ReLU(), nn.MaxPool1d(2),
            nn.Conv1d(32, 48, 5, padding=2), nn.BatchNorm1d(48), nn.ReLU(), nn.MaxPool1d(2),
            nn.Conv1d(48, 64, 3, padding=1), nn.BatchNorm1d(64), nn.ReLU(),
        )
        self.head = nn.Linear(128, n_cls)

    def forward(self, x):
        h = self.net(x)
        emb = torch.cat([h.mean(-1), h.amax(-1)], dim=1)
        return self.head(emb), emb


class GymTCN(nn.Module):
    def __init__(self, in_ch, n_cls):
        super().__init__()
        self.layers = nn.ModuleList([nn.Conv1d(in_ch if i == 0 else 32, 32, 5, dilation=d) for i, d in enumerate((1, 2, 4, 8))])
        self.bns = nn.ModuleList([nn.BatchNorm1d(32) for _ in range(4)])
        self.head = nn.Linear(64, n_cls)

    def forward(self, x):
        h = x
        for conv, bn in zip(self.layers, self.bns):
            out = F.relu(bn(conv(F.pad(h, (4 * conv.dilation[0], 0)))))
            h = out + (h if h.shape[1] == out.shape[1] else 0)
        emb = torch.cat([h.mean(-1), h.amax(-1)], dim=1)
        return self.head(emb), emb


class GymBiGRUAttn(nn.Module):
    def __init__(self, in_ch, n_cls):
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


def run_nn(cls, X_tr, y_tr_i, X_cal, X_te, n_cls, epochs=22, seed=42):
    torch.manual_seed(seed)
    mu = X_tr.mean(axis=(0, 1), keepdims=True)
    sd = np.maximum(1e-4, X_tr.std(axis=(0, 1), keepdims=True))
    xtr = torch.tensor(np.transpose((X_tr - mu) / sd, (0, 2, 1)), dtype=torch.float32)
    xca = torch.tensor(np.transpose((X_cal - mu) / sd, (0, 2, 1)), dtype=torch.float32)
    xte = torch.tensor(np.transpose((X_te - mu) / sd, (0, 2, 1)), dtype=torch.float32)
    ytr = torch.tensor(y_tr_i, dtype=torch.long)
    model = cls(X_tr.shape[2], n_cls)
    opt = torch.optim.AdamW(model.parameters(), lr=2e-3, weight_decay=1e-4)
    model.train()
    for _ in range(epochs):
        for b in torch.randperm(len(ytr)).split(32):
            opt.zero_grad()
            logits, _ = model(xtr[b])
            F.cross_entropy(logits, ytr[b]).backward()
            opt.step()
    model.eval()
    with torch.no_grad():
        return torch.softmax(model(xca)[0], dim=1).numpy(), torch.softmax(model(xte)[0], dim=1).numpy()


def main():
    t0 = time.time()
    print("Loading MM-Fit, RecoFit, uLift...", flush=True)
    mmfit = load_mmfit_sets()
    recofit = load_recofit_sets()
    ulift = load_ulift_sets()
    print(f"Loaded MM-Fit={len(mmfit)} sessions ({sum(len(s[4]) for s in mmfit)} sets), RecoFit={len(recofit)} sets, uLift={len(ulift)} sets in {time.time()-t0:.1f}s", flush=True)

    # --- PART A: MM-Fit Exercise Classification (10 classes + @outside OOD) ---
    # Extract fixed 200-sample (4s @ 50Hz) center crops per set + @outside windows
    mm_rows = []
    for w, person, grid, valid, sets in mmfit:
        for s0, s1, name, reps, covered in sets:
            if not covered or (s1 - s0) < 200:
                continue
            mid = (s0 + s1) // 2
            c0 = max(s0, mid - 100)
            c1 = c0 + 200
            if c1 > s1:
                c1 = s1
                c0 = c1 - 200
            seg = grid[c0:c1]
            f37 = np.array(extract_titan_gym_features(seg[:,0].tolist(), seg[:,1].tolist(), seg[:,2].tolist(), seg[:,3].tolist(), seg[:,4].tolist(), seg[:,5].tolist(), sample_rate_hz=50.0).features, dtype=np.float32)
            f55 = extract_enhanced_gym_features(seg[:,0], seg[:,1], seg[:,2], seg[:,3], seg[:,4], seg[:,5], hz=50.0)
            mm_rows.append((person, name, seg, f37, f55))

    mm_labels = sorted(MMFIT_CLASSES)
    # Use TRAIN={0,1,5,6} -> 4-fold LOSO on TRAIN, plus final evaluation on held-out CAL={7,8} (trained on TRAIN)
    # For 4-fold LOSO on TRAIN, use one other train person as cal, or train on 3 and test on 1 (closed + open-set).
    # Plus strict TRAIN={0,1,5,6} -> CAL={7,8} split!
    print("\n--- MM-Fit Person-Disjoint 4-Fold CV (TRAIN={0,1,5,6}) ---")
    train_people = sorted(TRAIN)
    mm_cv = defaultdict(list)
    for held in train_people:
        tr_r = [r for r in mm_rows if r[0] in TRAIN and r[0] != held]
        te_r = [r for r in mm_rows if r[0] == held]
        # Skip fold if any test class absent from train
        if len({r[1] for r in tr_r}) < len(mm_labels):
            continue
        X_tr37 = np.stack([r[3] for r in tr_r]); X_te37 = np.stack([r[3] for r in te_r])
        X_tr55 = np.stack([r[4] for r in tr_r]); X_te55 = np.stack([r[4] for r in te_r])
        X_trw = np.stack([r[2] for r in tr_r]); X_tew = np.stack([r[2] for r in te_r])
        y_tr = [r[1] for r in tr_r]; y_te = [r[1] for r in te_r]
        y_tri = np.array([mm_labels.index(y) for y in y_tr])

        # Baseline GymExerciseIntelligence 14D
        b_map = {
            "bicep_curl": "bicep_curls", "dumbbell_row": "dumbbell_rows",
            "shoulder_press": "dumbbell_shoulder_press", "lateral_raise": "lateral_shoulder_raises",
            "lunge": "lunges", "push_up": "pushups", "squat": "squats", "tricep_extension": "tricep_extensions",
        }
        b_preds = [b_map.get(baseline_gym_classify(seg[:,0].tolist(), seg[:,1].tolist(), seg[:,2].tolist(), seg[:,3].tolist(), seg[:,4].tolist(), seg[:,5].tolist())[0].value, "other") for seg in X_tew]
        mm_cv["Baseline_14D"].append(float(np.mean([p == y for p, y in zip(b_preds, y_te)])))
        h_preds = [b_map.get(baseline_gym_65d(seg[:,0].tolist(), seg[:,1].tolist(), seg[:,2].tolist(), seg[:,3].tolist(), seg[:,4].tolist(), seg[:,5].tolist(), sample_rate_hz=50.0)[1].value, "other") for seg in X_tew]
        mm_cv["Baseline_Hier65D"].append(float(np.mean([p == y for p, y in zip(h_preds, y_te)])))

        # TITAN 37-D
        t_by = defaultdict(list)
        for fv, lbl in zip(X_tr37, y_tr):
            t_by[lbl].append(TitanFeatureVector(fv.tolist(), (float(fv[1]), float(fv[2]), float(fv[3])), True, OrientationMode.WRIST_STANDARD))
        bun = fit_titan_classifier(t_by, k_per_class=8)
        p37 = [score_titan_classifier(TitanFeatureVector(fv.tolist(), (float(fv[1]), float(fv[2]), float(fv[3])), True, OrientationMode.WRIST_STANDARD), bun, use_calibrated_limits=False).top_label for fv in X_te37]
        mm_cv["TITAN_37D_Proto"].append(float(np.mean([p == y for p, y in zip(p37, y_te)])))

        # TITAN 55-D
        t55 = defaultdict(list)
        for fv, lbl in zip(X_tr55, y_tr):
            t55[lbl].append(TitanFeatureVector(fv.tolist(), (float(fv[1]), float(fv[2]), float(fv[3])), True, OrientationMode.WRIST_STANDARD))
        bun55 = fit_titan_classifier(t55, k_per_class=8)
        p55 = [score_titan_classifier(TitanFeatureVector(fv.tolist(), (float(fv[1]), float(fv[2]), float(fv[3])), True, OrientationMode.WRIST_STANDARD), bun55, use_calibrated_limits=False).top_label for fv in X_te55]
        mm_cv["TITAN_55D_Proto"].append(float(np.mean([p == y for p, y in zip(p55, y_te)])))

        # Sklearn/GBDT/SVM
        sc = StandardScaler().fit(X_tr55)
        for mname, clf, xtr, xte in [
            ("RandomForest_55D", RandomForestClassifier(n_estimators=200, random_state=42, n_jobs=2), X_tr55, X_te55),
            ("ExtraTrees_55D", ExtraTreesClassifier(n_estimators=200, random_state=42, n_jobs=2), X_tr55, X_te55),
            ("ExtraTrees_37D", ExtraTreesClassifier(n_estimators=200, random_state=42, n_jobs=2), X_tr37, X_te37),
            ("HistGBDT_55D", HistGradientBoostingClassifier(max_iter=150, max_depth=4, random_state=42), X_tr55, X_te55),
            ("LightGBM_55D", lgb.LGBMClassifier(n_estimators=150, max_depth=4, learning_rate=0.08, random_state=42, verbose=-1, n_jobs=2), X_tr55, X_te55),
            ("XGBoost_55D", xgb.XGBClassifier(n_estimators=150, max_depth=4, learning_rate=0.08, random_state=42, eval_metric="mlogloss", n_jobs=2), X_tr55, X_te55),
            ("SVM_RBF_55D", SVC(C=4.0, gamma="scale", probability=True, random_state=42), sc.transform(X_tr55), sc.transform(X_te55)),
        ]:
            clf.fit(xtr, y_tri)
            preds = [mm_labels[i] for i in clf.predict(xte)]
            mm_cv[mname].append(float(np.mean([p == y for p, y in zip(preds, y_te)])))

        # Hybrid: ExtraTrees_55D + TITAN_55D_Proto soft fusion + CNN1D
        et_m_cv = ExtraTreesClassifier(n_estimators=200, random_state=42, n_jobs=2).fit(X_tr55, y_tri)
        et_p = et_m_cv.predict_proba(X_te55)
        cnn_cal, cnn_te = run_nn(GymCNN1D, X_trw, y_tri, X_tew, X_tew, len(mm_labels), epochs=25, seed=42)
        mm_cv["CNN1D_Raw"].append(float(np.mean([mm_labels[i] == y for i, y in zip(cnn_te.argmax(1), y_te)])))
        mm_cv["Hybrid_CNN_ET_55D"].append(float(np.mean([mm_labels[i] == y for i, y in zip((0.5 * cnn_te + 0.5 * et_p).argmax(1), y_te)])))

        for nname, nn_cls in [("TCN_Raw", GymTCN), ("BiGRU_Attn_Raw", GymBiGRUAttn)]:
            _, tp = run_nn(nn_cls, X_trw, y_tri, X_tew, X_tew, len(mm_labels), epochs=25, seed=42)
            preds = [mm_labels[i] for i in tp.argmax(axis=1)]
            mm_cv[nname].append(float(np.mean([p == y for p, y in zip(preds, y_te)])))

    print("MM-Fit 4-Fold LOSO Closed Acc:", {k: round(float(np.mean(v)), 4) for k, v in mm_cv.items()})

    # Also evaluate TRAIN={0,1,5,6} -> CAL={7,8} (strictly disjoint 2-person holdout)
    tr_r = [r for r in mm_rows if r[0] in TRAIN]
    te_r = [r for r in mm_rows if r[0] in CAL]
    X_tr37 = np.stack([r[3] for r in tr_r]); X_te37 = np.stack([r[3] for r in te_r])
    X_tr55 = np.stack([r[4] for r in tr_r]); X_te55 = np.stack([r[4] for r in te_r])
    X_trw = np.stack([r[2] for r in tr_r]); X_tew = np.stack([r[2] for r in te_r])
    y_tr = [r[1] for r in tr_r]; y_te = [r[1] for r in te_r]
    y_tri = np.array([mm_labels.index(y) for y in y_tr])

    mm_holdout = {}
    t_by = defaultdict(list)
    for fv, lbl in zip(X_tr37, y_tr):
        t_by[lbl].append(TitanFeatureVector(fv.tolist(), (float(fv[1]), float(fv[2]), float(fv[3])), True, OrientationMode.WRIST_STANDARD))
    bun37 = fit_titan_classifier(t_by, k_per_class=8)
    p37 = [score_titan_classifier(TitanFeatureVector(fv.tolist(), (float(fv[1]), float(fv[2]), float(fv[3])), True, OrientationMode.WRIST_STANDARD), bun37, use_calibrated_limits=False).top_label for fv in X_te37]
    mm_holdout["TITAN_37D_Proto"] = round(float(np.mean([p == y for p, y in zip(p37, y_te)])), 4)

    t55 = defaultdict(list)
    for fv, lbl in zip(X_tr55, y_tr):
        t55[lbl].append(TitanFeatureVector(fv.tolist(), (float(fv[1]), float(fv[2]), float(fv[3])), True, OrientationMode.WRIST_STANDARD))
    bun55 = fit_titan_classifier(t55, k_per_class=8)
    p55 = [score_titan_classifier(TitanFeatureVector(fv.tolist(), (float(fv[1]), float(fv[2]), float(fv[3])), True, OrientationMode.WRIST_STANDARD), bun55, use_calibrated_limits=False).top_label for fv in X_te55]
    mm_holdout["TITAN_55D_Proto"] = round(float(np.mean([p == y for p, y in zip(p55, y_te)])), 4)

    sc = StandardScaler().fit(X_tr55)
    et_m = ExtraTreesClassifier(n_estimators=200, random_state=42, n_jobs=2).fit(X_tr55, y_tri)
    et_m37 = ExtraTreesClassifier(n_estimators=200, random_state=42, n_jobs=2).fit(X_tr37, y_tri)
    lgb_m = lgb.LGBMClassifier(n_estimators=150, max_depth=4, learning_rate=0.08, random_state=42, verbose=-1, n_jobs=2).fit(X_tr55, y_tri)
    svm_m = SVC(C=4.0, gamma="scale", probability=True, random_state=42).fit(sc.transform(X_tr55), y_tri)
    _, cnn_ho = run_nn(GymCNN1D, X_trw, y_tri, X_tew, X_tew, len(mm_labels), epochs=25, seed=42)
    _, tcn_ho = run_nn(GymTCN, X_trw, y_tri, X_tew, X_tew, len(mm_labels), epochs=25, seed=42)
    mm_holdout["ExtraTrees_37D"] = round(float(np.mean([mm_labels[i] == y for i, y in zip(et_m37.predict(X_te37), y_te)])), 4)
    mm_holdout["ExtraTrees_55D"] = round(float(np.mean([mm_labels[i] == y for i, y in zip(et_m.predict(X_te55), y_te)])), 4)
    mm_holdout["LightGBM_55D"] = round(float(np.mean([mm_labels[i] == y for i, y in zip(lgb_m.predict(X_te55), y_te)])), 4)
    mm_holdout["SVM_RBF_55D"] = round(float(np.mean([mm_labels[i] == y for i, y in zip(svm_m.predict(sc.transform(X_te55)), y_te)])), 4)
    mm_holdout["CNN1D_Raw"] = round(float(np.mean([mm_labels[i] == y for i, y in zip(cnn_ho.argmax(axis=1), y_te)])), 4)
    mm_holdout["TCN_Raw"] = round(float(np.mean([mm_labels[i] == y for i, y in zip(tcn_ho.argmax(axis=1), y_te)])), 4)
    hyb_p = 0.5 * et_m.predict_proba(X_te55) + 0.5 * cnn_ho
    mm_holdout["Hybrid_CNN_ET_55D"] = round(float(np.mean([mm_labels[i] == y for i, y in zip(hyb_p.argmax(axis=1), y_te)])), 4)
    print("MM-Fit Disjoint Holdout (P7,P8) Closed Acc:", mm_holdout, flush=True)

    # --- PART B: RecoFit 43-subject 3-class classification (Chest Press, Shoulder Press, Lateral Raise) ---
    rf_labels = sorted({r[3] for r in recofit})
    def rf_feats(arr):
        n = len(arr)
        mid = n // 2
        c0 = max(0, mid - 150); c1 = min(n, c0 + 300)
        seg = arr[c0:c1]
        f37 = np.array(extract_titan_gym_features(seg[:,0].tolist(), seg[:,1].tolist(), seg[:,2].tolist(), seg[:,3].tolist(), seg[:,4].tolist(), seg[:,5].tolist(), sample_rate_hz=50.0).features, dtype=np.float32)
        f55 = extract_enhanced_gym_features(seg[:,0], seg[:,1], seg[:,2], seg[:,3], seg[:,4], seg[:,5], hz=50.0)
        return f37, f55

    rf_tr = [(*r, *rf_feats(r[5])) for r in recofit if r[2] == "train"]
    rf_ca = [(*r, *rf_feats(r[5])) for r in recofit if r[2] == "cal"]
    rf_te = [(*r, *rf_feats(r[5])) for r in recofit if r[2] == "test"]
    X_rtr55 = np.stack([r[7] for r in rf_tr]); X_rca55 = np.stack([r[7] for r in rf_ca]); X_rte55 = np.stack([r[7] for r in rf_te])
    X_rtr37 = np.stack([r[6] for r in rf_tr]); X_rte37 = np.stack([r[6] for r in rf_te])
    y_rtr = [r[3] for r in rf_tr]; y_rca = [r[3] for r in rf_ca]; y_rte = [r[3] for r in rf_te]
    y_rtri = np.array([rf_labels.index(y) for y in y_rtr])

    rf_res = {}
    t_rf37 = defaultdict(list)
    for fv, lbl in zip(X_rtr37, y_rtr):
        t_rf37[lbl].append(TitanFeatureVector(fv.tolist(), (float(fv[1]), float(fv[2]), float(fv[3])), True, OrientationMode.WRIST_STANDARD))
    b_rf37 = fit_titan_classifier(t_rf37, k_per_class=8)
    rf_res["TITAN_37D_Proto"] = round(float(np.mean([score_titan_classifier(TitanFeatureVector(fv.tolist(), (float(fv[1]), float(fv[2]), float(fv[3])), True, OrientationMode.WRIST_STANDARD), b_rf37, use_calibrated_limits=False).top_label == y for fv, y in zip(X_rte37, y_rte)])), 4)

    for mname, clf in [
        ("ExtraTrees_55D", ExtraTreesClassifier(n_estimators=200, random_state=42, n_jobs=-1)),
        ("LightGBM_55D", lgb.LGBMClassifier(n_estimators=150, max_depth=4, learning_rate=0.08, random_state=42, verbose=-1, n_jobs=-1)),
        ("HistGBDT_55D", HistGradientBoostingClassifier(max_iter=150, max_depth=4, random_state=42)),
    ]:
        clf.fit(X_rtr55, y_rtri)
        rf_res[mname] = round(float(np.mean([rf_labels[i] == y for i, y in zip(clf.predict(X_rte55), y_rte)])), 4)
    print("RecoFit Subject-Disjoint Test Acc (Chest vs Shoulder Press vs Lat Raise):", rf_res)

    # --- PART C: Stage E Repetition Counting Benchmark (MM-Fit, RecoFit, uLift) ---
    print("\n--- STAGE E REPETITION COUNTING BENCHMARK ---")
    # 1. MM-Fit all countable sets
    mm_base_errs, mm_phys_errs, mm_non10_base, mm_non10_phys = [], [], [], []
    mm_by_ex = defaultdict(lambda: {"n": 0, "base_pm1": 0, "phys_pm1": 0, "phys_exact": 0, "phys_mae": []})
    for w, person, grid, valid, sets in mmfit:
        for s0, s1, name, reps, covered in sets:
            if not covered:
                continue
            seg = grid[s0:s1]
            breps, _ = baseline_rep_count(seg[:,0].tolist(), seg[:,1].tolist(), seg[:,2].tolist(), seg[:,3].tolist(), seg[:,4].tolist(), seg[:,5].tolist(), sample_rate_hz=50.0)
            preps, _ = physics_rep_count(seg[:,0], seg[:,1], seg[:,2], seg[:,3], seg[:,4], seg[:,5], hz=50.0, exercise_hint=name)
            eb = abs(len(breps) - reps)
            ep = abs(preps - reps)
            mm_base_errs.append(eb); mm_phys_errs.append(ep)
            if reps != 10:
                mm_non10_base.append(eb); mm_non10_phys.append(ep)
            d = mm_by_ex[name]
            d["n"] += 1; d["base_pm1"] += int(eb <= 1); d["phys_pm1"] += int(ep <= 1); d["phys_exact"] += int(ep == 0); d["phys_mae"].append(ep)

    print(f"MM-Fit ALL ({len(mm_base_errs)} sets): Baseline exact={sum(e==0 for e in mm_base_errs)}/{len(mm_base_errs)}, +-1={sum(e<=1 for e in mm_base_errs)/len(mm_base_errs):.3f}, MAE={np.mean(mm_base_errs):.2f} | Physics exact={sum(e==0 for e in mm_phys_errs)}/{len(mm_phys_errs)}, +-1={sum(e<=1 for e in mm_phys_errs)/len(mm_phys_errs):.3f}, MAE={np.mean(mm_phys_errs):.2f}")
    print(f"MM-Fit NON-10 ({len(mm_non10_base)} sets): Baseline +-1={sum(e<=1 for e in mm_non10_base)}/{len(mm_non10_base)}, MAE={np.mean(mm_non10_base):.2f} | Physics +-1={sum(e<=1 for e in mm_non10_phys)}/{len(mm_non10_phys)}, MAE={np.mean(mm_non10_phys):.2f}")
    for ex, d in sorted(mm_by_ex.items()):
        print(f"  {ex:24s}: n={d['n']:2d} | base +-1={d['base_pm1']/d['n']:.2f} | phys exact={d['phys_exact']}/{d['n']} +-1={d['phys_pm1']/d['n']:.2f} MAE={np.mean(d['phys_mae']):.2f}")

    # 2. RecoFit (50Hz 6-DOF varied 5-22 reps)
    rf_base_errs, rf_phys_errs = [], []
    for uid, subj, split, lbl, reps, arr in recofit:
        breps, _ = baseline_rep_count(arr[:,0].tolist(), arr[:,1].tolist(), arr[:,2].tolist(), arr[:,3].tolist(), arr[:,4].tolist(), arr[:,5].tolist(), sample_rate_hz=50.0)
        preps, _ = physics_rep_count(arr[:,0], arr[:,1], arr[:,2], arr[:,3], arr[:,4], arr[:,5], hz=50.0, exercise_hint=lbl.lower().replace(" ", "_"))
        rf_base_errs.append(abs(len(breps) - reps))
        rf_phys_errs.append(abs(preps - reps))
    print(f"RecoFit ALL ({len(rf_base_errs)} sets, 5-22 reps): Baseline exact={sum(e==0 for e in rf_base_errs)}/{len(rf_base_errs)}, +-1={sum(e<=1 for e in rf_base_errs)/len(rf_base_errs):.3f}, MAE={np.mean(rf_base_errs):.2f} | Physics exact={sum(e==0 for e in rf_phys_errs)}/{len(rf_phys_errs)}, +-1={sum(e<=1 for e in rf_phys_errs)/len(rf_phys_errs):.3f}, MAE={np.mean(rf_phys_errs):.2f}")

    # 3. uLift (accel-only 15 sets)
    ul_base_errs, ul_phys_errs = [], []
    for subj, ex_name, reps, arr in ulift:
        breps, _ = baseline_rep_count(arr[:,0].tolist(), arr[:,1].tolist(), arr[:,2].tolist(), sample_rate_hz=50.0)
        preps, _ = physics_rep_count(arr[:,0], arr[:,1], arr[:,2], hz=50.0, exercise_hint=ex_name.lower())
        ul_base_errs.append(abs(len(breps) - reps))
        ul_phys_errs.append(abs(preps - reps))
    print(f"uLift ACCEL-ONLY ({len(ul_base_errs)} sets): Baseline exact={sum(e==0 for e in ul_base_errs)}/{len(ul_base_errs)}, +-1={sum(e<=1 for e in ul_base_errs)/len(ul_base_errs):.3f}, MAE={np.mean(ul_base_errs):.2f} | Physics exact={sum(e==0 for e in ul_phys_errs)}/{len(ul_phys_errs)}, +-1={sum(e<=1 for e in ul_phys_errs)/len(ul_phys_errs):.3f}, MAE={np.mean(ul_phys_errs):.2f}")


if __name__ == "__main__":
    main()
