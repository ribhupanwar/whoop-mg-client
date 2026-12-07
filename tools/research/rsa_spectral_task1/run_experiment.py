"""TASK 1: RSA spectral validation experiment driver. SHADOW RESEARCH ONLY.

Design (fully crossed unless noted):
  heart rate ........ 40, 45, 50, 55, 60, 65 bpm
  modulation ........ none; weak (A=0.02) and strong (A=0.08) at 0.15, 0.25, 0.35 Hz;
                      out-of-band control (A=0.08 at 0.45 Hz)
  missing packets ... 0 %, 10 % (whole-second packets dropped, same pattern for all arms)
  timestamp jitter .. 0 s, 0.03 s (Gaussian, added to the analyser's beat times)
  timing model ...... truth (simulated beat times), synthetic (app's within-second spread)
  run rule .......... floor (production longest_run), gap_rel (sensitivity rule)
  window ............ short 60 s (10 per 600 s segment), long 300 s (2 per segment)
  seeds ............. 0 .. N-1, one simulated 600 s segment per seed

Beat-train noise is keyed by (heart rate, seed) only, so the none / weak / strong
conditions share the same beat-noise sequence (paired design). No anchor semantics
are used. Every RNG is seeded from a deterministic CRC32 key.

Usage:
  python run_experiment.py --hr 40 45 50 55 60 65 --seeds 20 --out_dir results
"""
import argparse
import csv
import os
import time
import zlib

import numpy as np

import methods as M
import rsa_timing_sim as ref

SEG_S = 600.0
MISSING = (0.0, 0.10)
JITTER_S = (0.0, 0.03)
TIMINGS = ("truth", "synthetic")
RULES = ("floor", "gap_rel")
WINDOWS = {"short": 60.0, "long": 300.0}

# name, amplitude, respiratory frequency (Hz; None for no modulation), role
CONDITIONS = [
    ("none", 0.0, None, "null"),
    ("weak_015", 0.02, 0.15, "weak"),
    ("weak_025", 0.02, 0.25, "weak"),
    ("weak_035", 0.02, 0.35, "weak"),
    ("strong_015", 0.08, 0.15, "strong"),
    ("strong_025", 0.08, 0.25, "strong"),
    ("strong_035", 0.08, 0.35, "strong"),
    ("oob_strong_045", 0.08, 0.45, "out_of_band"),
]

FIELDS = (["hr", "seed", "cond", "role", "amp", "fr", "missing", "jitter_s", "timing",
           "rule", "window", "win_idx", "win_t0", "win_beats"] + M.FEATURE_KEYS)


def key_seed(*parts):
    """Deterministic 32-bit seed from a tuple of values (CRC32, not Python hash)."""
    return zlib.crc32("|".join(str(p) for p in parts).encode("utf-8")) & 0xFFFFFFFF


def simulate_beats(hr, amp, fr, rng, T=SEG_S):
    """Same generative model as ref.true_beats, with the respiratory frequency as an
    argument (the repository function reads the module constant ref.FR)."""
    m = 60000.0 / hr
    t = [0.0]
    rr = [np.nan]
    while t[-1] < T + 5:
        fr_eff = fr if fr is not None else 0.25
        r = m * (1 + amp * np.sin(2 * np.pi * fr_eff * t[-1])) + rng.normal(0, ref.NOISE * m)
        r = float(np.clip(r, 300, 2000))
        t.append(t[-1] + r / 1000.0)
        rr.append(r)
    return np.array(t), np.array(rr)


def analyzer_beats(pkts, timing):
    """Beat times and RR values as the analyser would see them, with no anchor semantics."""
    if timing == "truth":
        t = np.concatenate([p[1] for p in pkts])
        rr = np.concatenate([p[2] for p in pkts])
    elif timing == "synthetic":
        t, rr = ref.timeline(pkts, "synthetic")
    else:
        raise ValueError(timing)
    order = np.argsort(t, kind="stable")
    return t[order], rr[order]


def apply_jitter(t, rr, sigma, rng):
    if sigma <= 0:
        return t, rr
    t = t + rng.normal(0.0, sigma, size=len(t))
    order = np.argsort(t, kind="stable")
    return t[order], rr[order]


def _fmt(x):
    if isinstance(x, (float, np.floating)):
        return "nan" if not np.isfinite(x) else f"{float(x):.6g}"
    return x


def run_hr(hr, seeds, out_path):
    t_start = time.time()
    n_rows = 0
    with open(out_path, "w", newline="") as fh:
        writer = csv.writer(fh)
        writer.writerow(FIELDS)
        for seed in range(seeds):
            for cond, amp, fr, role in CONDITIONS:
                rng_sim = np.random.default_rng(key_seed("sim", hr, seed))
                t, rr = simulate_beats(hr, amp, fr, rng_sim)
                for miss in MISSING:
                    rng_p = np.random.default_rng(key_seed("pkt", hr, seed, miss))
                    pkts = ref.packets(t, rr, rng_p, p_missing=miss, p_dup=0.0)
                    for timing in TIMINGS:
                        t_a, rr_a = analyzer_beats(pkts, timing)
                        for jit in JITTER_S:
                            rng_j = np.random.default_rng(
                                key_seed("jit", hr, seed, cond, miss, timing, jit))
                            t_j, rr_j = apply_jitter(t_a, rr_a, jit, rng_j)
                            for rule in RULES:
                                for wname, wlen in WINDOWS.items():
                                    for wi in range(int(SEG_S // wlen)):
                                        w0, w1 = wi * wlen, (wi + 1) * wlen
                                        sel = (t_j >= w0) & (t_j < w1)
                                        tw, rw = t_j[sel], rr_j[sel]
                                        rng_s = np.random.default_rng(key_seed(
                                            "sur", hr, seed, cond, miss, timing, jit,
                                            rule, wname, wi))
                                        feats = M.evaluate_window(tw, rw, rule, rng_s)
                                        row = [hr, seed, cond, role, amp,
                                               "" if fr is None else fr, miss, jit,
                                               timing, rule, wname, wi, w0, len(tw)]
                                        row += [_fmt(feats[k]) for k in M.FEATURE_KEYS]
                                        writer.writerow(row)
                                        n_rows += 1
        fh.flush()
    print(f"hr={hr} seeds={seeds} rows={n_rows} elapsed={time.time() - t_start:.1f}s "
          f"-> {out_path}", flush=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--hr", type=int, nargs="+", default=[40, 45, 50, 55, 60, 65])
    ap.add_argument("--seeds", type=int, default=20)
    ap.add_argument("--out_dir", default="results")
    args = ap.parse_args()
    os.makedirs(args.out_dir, exist_ok=True)
    for hr in args.hr:
        run_hr(hr, args.seeds, os.path.join(args.out_dir, f"rsa_hr{hr:03d}.csv"))


if __name__ == "__main__":
    main()
