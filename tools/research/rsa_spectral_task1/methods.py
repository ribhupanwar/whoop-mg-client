"""Four spectral RSA estimators compared in TASK 1. SHADOW RESEARCH ONLY.

Imports primitives from an unmodified copy of the repository file
tools/research/rsa_timing_sim.py (vendor/). No WHOOP beat-anchor semantics are
used: the only beat-time models are the simulator's true beat times and the
app's current synthetic within-second spread (ref.timeline mode 'synthetic').

Estimators. All operate on one run (t, rr) chosen by a run rule.

  M1 fft_peak     Existing statistic. 4 Hz linear resample, mean removed, DFT power
                  in 0.15-0.40 Hz, value = peak bin / band sum.
  M2 fft_rl_norm  Run-length-normalised M1. K = number of in-band DFT bins of the
                  run. The white-noise expectation of the peak share, b_K, is
                  computed by Monte Carlo for K iid exponential bins (the power of
                  a white real DFT bin). value = (M1 - b_K) / (1 - b_K).
  M3 ls_matched   Lomb-Scargle on the irregular beat times, with the band grid
                  spaced at the run's own frequency resolution df = 1 / T_run, so
                  the number of grid points equals the DFT bin count of M1.
                  value = peak / sum over the band grid.
  M4 surrogate_z  M1 normalised against N_SURR surrogates: RR values permuted among
                  the fixed beat times of the same run. value = (M1 - mean) / sd,
                  with a permutation rank p-value.

Reference arm (not one of the four): ls_fixed60, the 60-point fixed grid used by
the repository's lomb_peak_fraction, so the matched grid can be compared with it.

NaN convention: a run with fewer than MIN_BEATS beats gives NaN for every
method. Method-specific validity is checked inside each estimator.
"""
import os
import sys

import numpy as np
from scipy.signal import lombscargle

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "vendor"))
import rsa_timing_sim as ref  # noqa: E402  (unmodified repository file)

BAND = (0.15, 0.40)     # Hz, respiratory band used by SleepStager
STEP = 0.25             # s, 4 Hz resample grid used by SleepStager
MIN_BEATS = 12          # minimum run length (repository)
MIN_GRID = 16           # minimum resampled samples (repository)
N_SURR = 99             # permutations for M4
K_MAX_TABLE = 160       # largest K in the null table (runs of up to 300 s give K <= 75)
NULL_DRAWS = 20000
NULL_SEED = 20261207    # fixed seed for the null table


def null_expected_peak_share(kmax=K_MAX_TABLE, draws=NULL_DRAWS, seed=NULL_SEED):
    """b_K = E[max_j X_j / sum_j X_j] for K iid Exp(1) bins, with Monte Carlo SE."""
    rng = np.random.default_rng(seed)
    b = np.full(kmax + 1, np.nan)
    se = np.full(kmax + 1, np.nan)
    for K in range(1, kmax + 1):
        x = rng.exponential(size=(draws, K))
        share = x.max(axis=1) / x.sum(axis=1)
        b[K] = share.mean()
        se[K] = share.std(ddof=1) / np.sqrt(draws)
    return b, se


NULL_B, NULL_SE = null_expected_peak_share()


# ----------------------------------------------------------------------------
# Run rules (which beats form the analysed run)
# ----------------------------------------------------------------------------

def run_floor(t, rr):
    """Production rule: repository longest_run (floor-second pairing)."""
    return np.asarray(ref.longest_run(t, rr), dtype=int)


def run_gap_rel(t, rr, k=1.5):
    """Sensitivity rule: a time step breaks the run only if it exceeds k times the
    RR interval of the later beat, i.e. only when beats are plausibly missing.
    Not a production rule. Included because the production rule removes most
    runs below 55 bpm, which leaves nothing to compare."""
    n = len(t)
    if n == 0:
        return np.array([], dtype=int)
    runs, cur = [], [0]
    for i in range(1, n):
        dt = t[i] - t[i - 1]
        if dt <= 0 or dt > k * rr[i] / 1000.0:
            runs.append(cur)
            cur = [i]
        else:
            cur.append(i)
    runs.append(cur)
    return np.asarray(max(runs, key=len), dtype=int)


RUN_RULES = {"floor": run_floor, "gap_rel": run_gap_rel}


# ----------------------------------------------------------------------------
# Shared helpers
# ----------------------------------------------------------------------------

def _grid(tt):
    """Repository grid rules for SleepStager.contiguousRespRegularity."""
    t0, t1 = tt[0], tt[-1]
    if not t1 > t0:
        return None
    count = int(np.ceil((t1 - t0) / STEP - 1e-9))
    if count < MIN_GRID:
        return None
    k_lo = int(np.ceil(BAND[0] * STEP * count))
    k_hi = int(np.floor(BAND[1] * STEP * count))
    if k_hi < k_lo:
        return None
    return t0 + STEP * np.arange(count), k_lo, k_hi


def _band_power(tt, rv, g):
    grid, k_lo, k_hi = g
    x = np.interp(grid, tt, rv)
    x = x - x.mean()
    return np.abs(np.fft.fft(x)[k_lo:k_hi + 1]) ** 2


def _peak_share(p):
    s = p.sum()
    return p.max() / s if s > 0 else np.nan


# ----------------------------------------------------------------------------
# The four estimators (plus the fixed-grid reference)
# ----------------------------------------------------------------------------

def m1_fft_peak(tt, rv):
    """Existing peak-fraction statistic. Returns (value, number of band bins)."""
    g = _grid(tt)
    if g is None:
        return np.nan, 0
    p = _band_power(tt, rv, g)
    return _peak_share(p), len(p)


def m2_fft_rl_norm(tt, rv):
    """Run-length-normalised peak fraction. Returns (value, number of band bins)."""
    pf, K = m1_fft_peak(tt, rv)
    if not np.isfinite(pf) or K < 2:
        return np.nan, K
    if K > K_MAX_TABLE:
        raise ValueError(f"K={K} exceeds the null table (K_MAX_TABLE={K_MAX_TABLE})")
    b = NULL_B[K]
    return (pf - b) / (1.0 - b), K


def m3_ls_matched(tt, rv):
    """Lomb-Scargle peak fraction on a grid matched to the run's resolution.
    Returns (value, number of frequency points)."""
    T = tt[-1] - tt[0]
    if not T > 0:
        return np.nan, 0
    df = 1.0 / T
    n = int(np.floor((BAND[1] - BAND[0]) / df + 1e-9)) + 1
    if n < 4:
        return np.nan, n
    f = BAND[0] + df * np.arange(n)
    x = rv - rv.mean()
    p = lombscargle(tt - tt[0], x, 2 * np.pi * f, normalize=False)
    return _peak_share(p), n


def m3b_ls_fixed60(tt, rv):
    """Reference: repository lomb_peak_fraction grid (60 points over the band)."""
    f_band = np.linspace(BAND[0], BAND[1], 60)
    p = lombscargle(tt, rv - rv.mean(), 2 * np.pi * f_band, normalize=False)
    return _peak_share(p), 60


def m4_surrogate_z(tt, rv, rng, n_surr=N_SURR):
    """Surrogate-normalised M1. Returns (z, permutation p, surrogate mean, surrogate sd).
    The surrogates permute RR values among the fixed beat times of the same run."""
    g = _grid(tt)
    nan4 = (np.nan, np.nan, np.nan, np.nan)
    if g is None:
        return nan4
    obs = _peak_share(_band_power(tt, rv, g))
    if not np.isfinite(obs):
        return nan4
    surr = np.empty(n_surr)
    for j in range(n_surr):
        surr[j] = _peak_share(_band_power(tt, rv[rng.permutation(len(rv))], g))
    surr = surr[np.isfinite(surr)]
    if len(surr) < 2:
        return nan4
    mu, sd = surr.mean(), surr.std(ddof=1)
    z = (obs - mu) / sd if sd > 1e-12 else np.nan
    p = (1 + np.sum(surr >= obs)) / (len(surr) + 1)
    return z, p, mu, sd


# ----------------------------------------------------------------------------
# Evaluate all estimators on one analysis window
# ----------------------------------------------------------------------------

FEATURE_KEYS = ["m1", "m1_bins", "m2", "m3", "m3_freqs", "m3b", "m4_z", "m4_p",
                "m4_mu", "m4_sd", "run_beats", "run_span_s"]


def evaluate_window(t, rr, rule, rng):
    """t, rr: beat times (s) and RR (ms) inside one window, sorted by time.
    rule: key of RUN_RULES. rng: numpy Generator for the M4 permutations.
    Returns a dict with one value per estimator and the run descriptors."""
    out = {k: np.nan for k in FEATURE_KEYS}
    out["m1_bins"] = out["m3_freqs"] = 0
    idx = RUN_RULES[rule](t, rr)
    out["run_beats"] = len(idx)
    if len(idx) < MIN_BEATS:
        return out
    tt, rv = t[idx], rr[idx]
    out["run_span_s"] = tt[-1] - tt[0]
    out["m1"], out["m1_bins"] = m1_fft_peak(tt, rv)
    out["m2"], _ = m2_fft_rl_norm(tt, rv)
    out["m3"], out["m3_freqs"] = m3_ls_matched(tt, rv)
    out["m3b"], _ = m3b_ls_fixed60(tt, rv)
    out["m4_z"], out["m4_p"], out["m4_mu"], out["m4_sd"] = m4_surrogate_z(tt, rv, rng)
    return out
