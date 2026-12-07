"""TASK 1 analysis: availability, false-positive behaviour and discrimination.

Reads results/rsa_hr*.csv written by run_experiment.py and writes:
  results/summary_cells.csv        one row per method x heart rate x run rule x timing
                                   x window x missing x jitter
  results/summary_threshold.csv    the single threshold used per method and window length
  results/summary_tables.md        compact tables used in REPORT.md

Threshold protocol (same for every method): tau(method, window) is the 95th percentile
of that method's finite null (no modulation) values, pooled over all heart rates and
all other factors for that window length. False-positive rate is the share of null
windows above tau in each cell, so a method whose null baseline depends on heart rate
or run length shows it directly. The M4 permutation FP rate (share of null windows with
permutation p < 0.05) is reported separately, because M4 is calibrated against its own
surrogates.

Discrimination: AUC (Mann-Whitney, threshold-free) of each modulated condition against
the null condition within each cell, and the detection rate at tau.
"""
import glob
import os

import numpy as np
import pandas as pd
from scipy.stats import rankdata

HERE = os.path.dirname(os.path.abspath(__file__))
RES = os.path.join(HERE, "results")

METHODS = {
    "m1": "M1 fft_peak (existing)",
    "m2": "M2 fft_rl_norm",
    "m3": "M3 ls_matched",
    "m3b": "ref ls_fixed60 (repo grid)",
    "m4_z": "M4 surrogate_z",
}
CELL_KEYS = ["hr", "rule", "timing", "window", "missing", "jitter_s"]
WINDOWS = ["short", "long"]
MIN_N = 20   # cells with fewer null or strong windows are not interpreted


def load():
    files = sorted(glob.glob(os.path.join(RES, "rsa_hr*.csv")))
    if not files:
        raise SystemExit("no results found; run run_experiment.py first")
    # keep_default_na=False: the role label "null" must not be read as a missing value
    na = ["", "nan", "NaN"]
    return pd.concat([pd.read_csv(f, keep_default_na=False, na_values=na) for f in files],
                     ignore_index=True)


def auc(x1, x0):
    """P(x1 > x0) with ties counted as one half. NaN values are dropped."""
    x1 = np.asarray(x1, dtype=float)
    x0 = np.asarray(x0, dtype=float)
    x1 = x1[np.isfinite(x1)]
    x0 = x0[np.isfinite(x0)]
    if len(x1) < 2 or len(x0) < 2:
        return np.nan
    r = rankdata(np.concatenate([x1, x0]))
    u = r[: len(x1)].sum() - len(x1) * (len(x1) + 1) / 2.0
    return u / (len(x1) * len(x0))


def thresholds(df):
    null = df[df.role == "null"]
    tau = {}
    for m in METHODS:
        for w in WINDOWS:
            v = null.loc[null.window == w, m].dropna().to_numpy()
            tau[(m, w)] = float(np.percentile(v, 95)) if len(v) else np.nan
    return tau


def summarise(df, tau):
    rows = []
    for keys, g in df.groupby(CELL_KEYS, sort=True):
        hr, rule, timing, window, missing, jitter = keys
        null = g[g.role == "null"]
        weak = g[g.role == "weak"]
        strong = g[g.role == "strong"]
        oob = g[g.role == "out_of_band"]
        for m, label in METHODS.items():
            t = tau[(m, window)]
            nv = null[m].to_numpy(dtype=float)
            sv = strong[m].to_numpy(dtype=float)
            wv = weak[m].to_numpy(dtype=float)
            ov = oob[m].to_numpy(dtype=float)
            nf = nv[np.isfinite(nv)]
            row = {
                "method": label, "key": m, "hr": hr, "rule": rule, "timing": timing,
                "window": window, "missing": missing, "jitter_s": jitter,
                "n_null": len(nv), "n_strong": len(sv),
                "avail_null": float(np.isfinite(nv).mean()) if len(nv) else np.nan,
                "avail_weak": float(np.isfinite(wv).mean()) if len(wv) else np.nan,
                "avail_strong": float(np.isfinite(sv).mean()) if len(sv) else np.nan,
                "avail_oob": float(np.isfinite(ov).mean()) if len(ov) else np.nan,
                "null_mean": float(nf.mean()) if len(nf) else np.nan,
                "null_sd": float(nf.std(ddof=1)) if len(nf) > 1 else np.nan,
                "null_p95": float(np.percentile(nf, 95)) if len(nf) else np.nan,
                "tau": t,
                "fp_at_tau": float(np.mean(nf > t)) if len(nf) else np.nan,
                "det_weak": float(np.mean(wv[np.isfinite(wv)] > t)) if np.isfinite(wv).any() else np.nan,
                "det_strong": float(np.mean(sv[np.isfinite(sv)] > t)) if np.isfinite(sv).any() else np.nan,
                "det_oob": float(np.mean(ov[np.isfinite(ov)] > t)) if np.isfinite(ov).any() else np.nan,
                "auc_weak": auc(wv, nv),
                "auc_strong": auc(sv, nv),
                "auc_oob": auc(ov, nv),
            }
            n_null_f = int(np.isfinite(nv).sum())
            n_strong_f = int(np.isfinite(sv).sum())
            row["n_null_finite"] = n_null_f
            row["n_strong_finite"] = n_strong_f
            row["sufficient"] = bool(n_null_f >= MIN_N and n_strong_f >= MIN_N)
            if m == "m4_z":
                pv = null["m4_p"].to_numpy(dtype=float)
                pv = pv[np.isfinite(pv)]
                row["fp_perm05"] = float(np.mean(pv < 0.05)) if len(pv) else np.nan
            else:
                row["fp_perm05"] = np.nan
            rows.append(row)
    return pd.DataFrame(rows)


def main():
    df = load()
    # common support: windows where every method returns a finite value
    df["common"] = np.isfinite(df[list(METHODS)].to_numpy(dtype=float)).all(axis=1)
    cells_all, thr_all = [], []
    for support in ("own", "common"):
        sub = df if support == "own" else df[df.common]
        tau = thresholds(sub)
        c = summarise(sub, tau)
        c.insert(0, "support", support)
        cells_all.append(c)
        for (m, w), v in tau.items():
            thr_all.append({"support": support, "key": m, "method": METHODS[m],
                            "window": w, "tau": v})
        print(f"support={support}: rows={len(sub)}")
        for (m, w), v in tau.items():
            print(f"  {m:5s} {w:5s} tau={v:.4f}")
    pd.concat(cells_all, ignore_index=True).to_csv(os.path.join(RES, "summary_cells.csv"),
                                                   index=False)
    pd.DataFrame(thr_all).to_csv(os.path.join(RES, "summary_threshold.csv"), index=False)


if __name__ == "__main__":
    main()
