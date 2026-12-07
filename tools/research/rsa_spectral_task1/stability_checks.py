"""TASK 1 numerical-stability checks. SHADOW RESEARCH ONLY.

1. Reproduction: M1 and ls_fixed60 must equal the repository functions
   rsa_peak_fraction and lomb_peak_fraction on the same beat arrays (same run rule).
2. Invariance: shifting all times (by 0.37 s, and by an epoch-scale offset of
   1.7e9 s, as unix timestamps are) and scaling RR (ms to other units) should leave
   the features unchanged.
3. Surrogate Monte Carlo error: M4 with 99 permutations is compared with 999, and
   the spread across three surrogate seeds is reported.
4. Null-table error: the Monte Carlo standard error of b_K used by M2.
5. Degenerate outputs over the full results: NaN counts, out-of-range values,
   infinities, and near-zero surrogate standard deviations.

Writes results/stability.json and prints a short summary.
"""
import glob
import json
import os

import numpy as np
import pandas as pd

import methods as M
import rsa_timing_sim as ref
import run_experiment as R

HERE = os.path.dirname(os.path.abspath(__file__))
RES = os.path.join(HERE, "results")


def sample_windows(n_seeds=3):
    """Long and short analysis windows from a few seeds, both timing models, clean."""
    out = []
    for hr in (40, 45, 50, 55, 60, 65):
        for seed in range(n_seeds):
            for amp, fr in ((0.0, None), (0.08, 0.25)):
                rng = np.random.default_rng(R.key_seed("sim", hr, seed))
                t, rr = R.simulate_beats(hr, amp, fr, rng)
                pk = ref.packets(t, rr, np.random.default_rng(R.key_seed("pkt", hr, seed, 0.0)),
                                 p_missing=0.0)
                for timing in ("truth", "synthetic"):
                    ta, ra = R.analyzer_beats(pk, timing)
                    for w0, w1 in ((0.0, 300.0), (120.0, 180.0)):
                        s = (ta >= w0) & (ta < w1)
                        out.append((hr, timing, ta[s], ra[s]))
    return out


def max_abs_diff(a, b):
    a = np.asarray(a, dtype=float)
    b = np.asarray(b, dtype=float)
    both = np.isfinite(a) & np.isfinite(b)
    mismatch = int(np.sum(np.isfinite(a) != np.isfinite(b)))
    diff = float(np.max(np.abs(a[both] - b[both]))) if both.any() else 0.0
    return diff, mismatch


def check_reproduction(windows):
    m1_a, m1_b, ls_a, ls_b = [], [], [], []
    for _, _, t, rr in windows:
        rv_run = ref.longest_run(t, rr)
        if len(rv_run) >= 12:
            tt, rv = t[rv_run], rr[rv_run]
        else:
            tt = rv = None
        m1_ours = M.m1_fft_peak(tt, rv)[0] if tt is not None else np.nan
        ls_ours = M.m3b_ls_fixed60(tt, rv)[0] if tt is not None else np.nan
        m1_ref = ref.rsa_peak_fraction(t, rr)
        ls_ref = ref.lomb_peak_fraction(t, rr)
        m1_a.append(m1_ours); m1_b.append(m1_ref)
        ls_a.append(ls_ours); ls_b.append(ls_ref)
    d1, mm1 = max_abs_diff(m1_a, m1_b)
    d2, mm2 = max_abs_diff(ls_a, ls_b)
    return {
        "n_windows": len(windows),
        "m1_vs_ref_rsa_peak_fraction_max_abs_diff": d1,
        "m1_vs_ref_nan_mismatches": mm1,
        "m1_finite_count": int(np.isfinite(m1_a).sum()),
        "ls_fixed60_vs_ref_lomb_peak_fraction_max_abs_diff": d2,
        "ls_fixed60_vs_ref_nan_mismatches": mm2,
        "ls_fixed60_finite_count": int(np.isfinite(ls_a).sum()),
    }


def _features(t, rr, rule="gap_rel", seed=7, n_surr=M.N_SURR):
    idx = M.RUN_RULES[rule](t, rr)
    if len(idx) < M.MIN_BEATS:
        return {k: np.nan for k in ("m1", "m2", "m3", "m3b", "m4_z")}
    tt, rv = t[idx], rr[idx]
    rng = np.random.default_rng(seed)
    z = M.m4_surrogate_z(tt, rv, rng, n_surr=n_surr)[0]
    return {"m1": M.m1_fft_peak(tt, rv)[0], "m2": M.m2_fft_rl_norm(tt, rv)[0],
            "m3": M.m3_ls_matched(tt, rv)[0], "m3b": M.m3b_ls_fixed60(tt, rv)[0],
            "m4_z": z}


def check_invariance(windows):
    out = {}
    shifts = {"shift_0.37s": 0.37, "shift_epoch_1.7e9s": 1.7e9}
    scales = {"rr_x1000": 1000.0, "rr_x0.001": 0.001}
    base = [_features(t, rr) for _, _, t, rr in windows]
    for name, c in shifts.items():
        other = [_features(t + c, rr) for _, _, t, rr in windows]
        out[name] = {}
        for k in ("m1", "m2", "m3", "m3b", "m4_z"):
            diff, mism = max_abs_diff([b[k] for b in base], [o[k] for o in other])
            out[name][k] = {"max_abs_diff": diff, "nan_mismatches": mism}
    # RR scaling: keep the run chosen on the original units, so only the spectral
    # arithmetic is tested (the run rule itself is defined in milliseconds)
    for name, s in scales.items():
        scaled = []
        for _, _, t, rr in windows:
            idx = M.run_gap_rel(t, rr)
            if len(idx) < M.MIN_BEATS:
                scaled.append({k: np.nan for k in ("m1", "m2", "m3", "m3b", "m4_z")})
                continue
            tt, rv = t[idx], rr[idx] * s
            scaled.append({"m1": M.m1_fft_peak(tt, rv)[0], "m2": M.m2_fft_rl_norm(tt, rv)[0],
                           "m3": M.m3_ls_matched(tt, rv)[0], "m3b": M.m3b_ls_fixed60(tt, rv)[0],
                           "m4_z": M.m4_surrogate_z(tt, rv, np.random.default_rng(7))[0]})
        out[name] = {}
        for k in ("m1", "m2", "m3", "m3b", "m4_z"):
            diff, mism = max_abs_diff([b[k] for b in base], [o[k] for o in scaled])
            out[name][k] = {"max_abs_diff": diff, "nan_mismatches": mism}
    return out


def check_surrogates(windows, n_windows=60):
    """M4 z with 99 permutations versus 999, and the spread across surrogate seeds."""
    picks = [w for w in windows if len(M.run_gap_rel(w[2], w[3])) >= M.MIN_BEATS][:n_windows]
    z99_across_seeds, z_diff, z99_vals, z999_vals = [], [], [], []
    for _, _, t, rr in picks:
        idx = M.run_gap_rel(t, rr)
        tt, rv = t[idx], rr[idx]
        zs = [M.m4_surrogate_z(tt, rv, np.random.default_rng(s), n_surr=99)[0]
              for s in (11, 12, 13)]
        z999 = M.m4_surrogate_z(tt, rv, np.random.default_rng(11), n_surr=999)[0]
        z99_across_seeds.append(np.nanstd(zs, ddof=1))
        z_diff.append(abs(zs[0] - z999))
        z99_vals.append(zs[0]); z999_vals.append(z999)
    z99 = np.asarray(z99_vals); z999 = np.asarray(z999_vals)
    ok = np.isfinite(z99) & np.isfinite(z999)
    spread = np.asarray(z99_across_seeds)
    sd99 = []
    for _, _, t, rr in picks:
        idx = M.run_gap_rel(t, rr)
        sd99.append(M.m4_surrogate_z(t[idx], rr[idx], np.random.default_rng(11), n_surr=99)[3])
    sd99 = np.asarray(sd99)
    small = sd99 < 0.03
    return {
        "n_windows": len(picks),
        "frac_windows_z_spread_across_seeds_gt_0.5": float(np.nanmean(spread > 0.5)),
        "frac_windows_surrogate_sd_below_0.03": float(np.mean(small)),
        "median_z_spread_when_sd_below_0.03": float(np.nanmedian(spread[small])) if small.any() else np.nan,
        "median_z_spread_when_sd_at_least_0.03": float(np.nanmedian(spread[~small])) if (~small).any() else np.nan,
        "sd_of_z99_across_3_surrogate_seeds_median": float(np.nanmedian(z99_across_seeds)),
        "sd_of_z99_across_3_surrogate_seeds_max": float(np.nanmax(z99_across_seeds)),
        "abs_z99_minus_z999_median": float(np.nanmedian(z_diff)),
        "abs_z99_minus_z999_max": float(np.nanmax(z_diff)),
        "corr_z99_z999": float(np.corrcoef(z99[ok], z999[ok])[0, 1]) if ok.sum() > 2 else np.nan,
    }


def check_null_table():
    b, se = M.NULL_B, M.NULL_SE
    K = np.arange(2, M.K_MAX_TABLE + 1)
    return {
        "draws_per_K": M.NULL_DRAWS,
        "seed": M.NULL_SEED,
        "max_se_K2_to_K160": float(np.nanmax(se[2:])),
        "b_K_K2": float(b[2]), "b_K_K3": float(b[3]), "b_K_K16": float(b[16]),
        "b_K_K75": float(b[75]), "b_K_K160": float(b[160]),
        "b_K_monotone_decreasing_in_K": bool(np.all(np.diff(b[K]) < 0)),
    }


def check_degenerate():
    files = sorted(glob.glob(os.path.join(RES, "rsa_hr*.csv")))
    d = pd.concat([pd.read_csv(f, keep_default_na=False, na_values=["", "nan", "NaN"])
                   for f in files], ignore_index=True)
    out = {"rows": int(len(d))}
    for m in ("m1", "m2", "m3", "m3b", "m4_z"):
        v = d[m].to_numpy(dtype=float)
        fin = np.isfinite(v)
        rec = {"finite": int(fin.sum()), "nan": int((~fin).sum()),
               "inf": int(np.isinf(v).sum())}
        if m in ("m1", "m3", "m3b"):
            rec["outside_0_1"] = int(np.sum(fin & ((v < 0) | (v > 1))))
        if m == "m2":
            rec["max"] = float(np.nanmax(v)); rec["min"] = float(np.nanmin(v))
        if m == "m4_z":
            rec["abs_z_gt_10"] = int(np.sum(fin & (np.abs(v) > 10)))
            sd = d["m4_sd"].to_numpy(dtype=float)
            rec["surrogate_sd_below_1e-12"] = int(np.sum(np.isfinite(sd) & (sd < 1e-12)))
        out[m] = rec
    # NaN causes: run too short, or method-specific validity
    no_run = int((d.run_beats < M.MIN_BEATS).sum())
    out["rows_with_no_run_of_12_beats"] = no_run
    out["m3_nan_with_run_of_12_beats"] = int(
        ((d.run_beats >= M.MIN_BEATS) & ~np.isfinite(d.m3.to_numpy(dtype=float))).sum())
    out["m1_nan_with_run_of_12_beats"] = int(
        ((d.run_beats >= M.MIN_BEATS) & ~np.isfinite(d.m1.to_numpy(dtype=float))).sum())
    return out


def main():
    windows = sample_windows()
    report = {
        "reproduction": check_reproduction(windows),
        "invariance_max_abs_diff": check_invariance(windows),
        "surrogate_mc": check_surrogates(windows),
        "null_table": check_null_table(),
        "degenerate_outputs_full_results": check_degenerate(),
    }
    with open(os.path.join(RES, "stability.json"), "w") as fh:
        json.dump(report, fh, indent=2)
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
