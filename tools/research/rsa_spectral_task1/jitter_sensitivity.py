"""TASK 1 supplementary jitter sweep. SHADOW RESEARCH ONLY.

The main design used 0 and 30 ms timestamp jitter. A 30 ms error on a ~1 s beat
interval changes the resampled RR waveform very little, so a single level is a weak
test. This sweep adds 100 ms and 300 ms on the cells that are informative
(gap-rule runs, truth timing, clean packets, 60-s windows) at 45, 60 and 65 bpm.

Writes results/jitter_sensitivity.csv and prints AUC (weak and strong against none)
and the null mean per jitter level.
"""
import os

import numpy as np
import pandas as pd

import methods as M
import rsa_timing_sim as ref
import run_experiment as R
from analyze import auc

HERE = os.path.dirname(os.path.abspath(__file__))
RES = os.path.join(HERE, "results")

JITTERS = (0.0, 0.03, 0.10, 0.30)
HRS = (45, 60, 65)
SEEDS = 20
CONDS = {"none": (0.0, None), "weak": (0.02, 0.25), "strong": (0.08, 0.25)}
KEYS = ("m1", "m2", "m3", "m3b", "m4_z")


def main():
    rows = []
    for hr in HRS:
        for seed in range(SEEDS):
            for jit in JITTERS:
                for cname, (amp, fr) in CONDS.items():
                    rng = np.random.default_rng(R.key_seed("sim", hr, seed))
                    t, rr = R.simulate_beats(hr, amp, fr, rng)
                    pk = ref.packets(t, rr, np.random.default_rng(R.key_seed("pkt", hr, seed, 0.0)),
                                     p_missing=0.0)
                    ta, ra = R.analyzer_beats(pk, "truth")
                    rng_j = np.random.default_rng(R.key_seed("jit", hr, seed, cname, 0.0, "truth", jit))
                    tj, rj = R.apply_jitter(ta, ra, jit, rng_j)
                    for wi in range(10):
                        w0, w1 = wi * 60.0, (wi + 1) * 60.0
                        sel = (tj >= w0) & (tj < w1)
                        rng_s = np.random.default_rng(R.key_seed("sur", hr, seed, cname, jit, wi))
                        feats = M.evaluate_window(tj[sel], rj[sel], "gap_rel", rng_s)
                        rows.append({"hr": hr, "seed": seed, "cond": cname, "jitter_s": jit,
                                     "win_idx": wi, **{k: feats[k] for k in KEYS}})
    d = pd.DataFrame(rows)
    d.to_csv(os.path.join(RES, "jitter_sensitivity.csv"), index=False)

    print("AUC weak vs none and strong vs none, short windows, gap rule, truth timing")
    print("hr  jitter_s  method    AUC_weak  AUC_strong  null_mean  n_null_finite")
    for hr in HRS:
        for jit in JITTERS:
            for k in KEYS:
                s = d[(d.hr == hr) & (d.jitter_s == jit)]
                nul = s[s.cond == "none"][k].to_numpy(dtype=float)
                wk = s[s.cond == "weak"][k].to_numpy(dtype=float)
                st = s[s.cond == "strong"][k].to_numpy(dtype=float)
                print(f"{hr:3d} {jit:8.2f}  {k:6s}   {auc(wk, nul):7.2f}   {auc(st, nul):7.2f}"
                      f"     {np.nanmean(nul):6.3f}     {int(np.isfinite(nul).sum())}")


if __name__ == "__main__":
    main()
