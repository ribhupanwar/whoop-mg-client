"""Synthetic beat-timing simulation for respiratory-regularity (RSA) validation.

SHADOW RESEARCH ONLY. Not imported by the app. Synthetic physiology: a sinusoidal
RSA of amplitude A at FR Hz on a mean RR set by heart rate, with 1% beat noise.
It tests how each timing hypothesis and each feature behaves under a stated
generative model. It does NOT establish STRAP packet semantics or real physiology.

Replicates, as closely as is practical in Python:
- SleepStager.contiguousRespRegularity (4 Hz linear resample, mean removed,
  DFT power in 0.15-0.40 Hz, peak bin / band sum, >= 16 samples);
- SleepStager.rrQuality pairing rule (floor(t_i) - floor(t_{i-1}) <= 1);
- RMSSD pairing and minimum pair count.

Timing hypotheses for a packet at integer second s carrying n RR intervals:
- synthetic:    beat i at s + i/n (current app behaviour);
- last_anchor:  subsec_q15 = time of the packet's last beat, earlier beats
                reconstructed by subtracting RR intervals;
- first_anchor: subsec_q15 = time of the first beat, later beats by adding RR.
The anchor hypotheses are unverified. They are the candidate semantics to test.
"""
import numpy as np
from scipy.signal import lombscargle

FR = 0.25          # respiratory frequency, Hz (15 breaths/min)
NOISE = 0.01       # beat-to-beat noise, fraction of mean RR
T = 600            # seconds per simulated segment


def true_beats(hr, A, rng, T=T):
    m = 60000.0 / hr
    t = [0.0]; rr = [np.nan]
    while t[-1] < T + 5:
        r = m * (1 + A * np.sin(2 * np.pi * FR * t[-1])) + rng.normal(0, NOISE * m)
        r = float(np.clip(r, 300, 2000))
        t.append(t[-1] + r / 1000.0); rr.append(r)
    return np.array(t), np.array(rr)


def packets(t, rr, rng, p_missing=0.0, p_dup=0.0, cap=4):
    """Packet for second s carries RR intervals of beats in [s, s+1), up to 4 slots."""
    out = []
    for s in range(T):
        idx = np.where((t >= s) & (t < s + 1))[0]
        idx = idx[idx > 0]
        if len(idx) == 0:
            continue
        if rng.random() < p_missing:
            continue
        idx = idx[:cap]
        pk = (s, t[idx].copy(), rr[idx].copy())
        out.append(pk)
        if rng.random() < p_dup:
            out.append(pk)
    return out


def timeline(pkts, mode):
    ts, rrs = [], []
    seen = set()
    for s, tb, rr in pkts:
        if s in seen:
            continue
        seen.add(s)
        n = len(tb)
        if mode == 'synthetic':
            tt = s + np.arange(n) / n
        elif mode == 'last_anchor':
            tt = np.zeros(n); tt[-1] = tb[-1]
            for i in range(n - 2, -1, -1):
                tt[i] = tt[i + 1] - rr[i + 1] / 1000.0
        elif mode == 'first_anchor':
            tt = np.zeros(n); tt[0] = tb[0]
            for i in range(1, n):
                tt[i] = tt[i - 1] + rr[i] / 1000.0
        ts.extend(tt.tolist()); rrs.extend(rr.tolist())
    return np.array(ts), np.array(rrs)


def longest_run(t, rr):
    runs, cur = [], []
    for i in range(len(t)):
        if cur and not (t[i] > t[i - 1] and np.floor(t[i]) - np.floor(t[i - 1]) <= 1):
            runs.append(cur); cur = []
        cur.append(i)
    if cur:
        runs.append(cur)
    runs.sort(key=lambda r: -len(r))
    return runs[0] if runs else []


def rsa_peak_fraction(t, rr):
    run = longest_run(t, rr)
    if len(run) < 12:
        return np.nan
    tt, rv = t[run], rr[run]
    t0, t1 = tt[0], tt[-1]
    if t1 <= t0:
        return np.nan
    step = 0.25
    count = int(np.ceil((t1 - t0) / step - 1e-9))
    if count < 16:
        return np.nan
    grid = t0 + step * np.arange(count)
    x = np.interp(grid, tt, rv); x = x - x.mean()
    k_lo = int(np.ceil(0.15 * step * count)); k_hi = int(np.floor(0.40 * step * count))
    if k_hi < k_lo:
        return np.nan
    p = np.abs(np.fft.fft(x)[k_lo:k_hi + 1]) ** 2
    s = p.sum()
    return p.max() / s if s > 0 else np.nan


def lomb_peak_fraction(t, rr):
    run = longest_run(t, rr)
    if len(run) < 12:
        return np.nan
    tt, rv = t[run], rr[run] - rr[run].mean()
    f_band = np.linspace(0.15, 0.40, 60)
    p = lombscargle(tt, rv, 2 * np.pi * f_band, normalize=False)
    return p.max() / p.sum() if p.sum() > 0 else np.nan


def rmssd(t, rr):
    d2, n = 0.0, 0
    for i in range(1, len(t)):
        if t[i] > t[i - 1] and np.floor(t[i]) - np.floor(t[i - 1]) <= 1:
            d2 += (rr[i] - rr[i - 1]) ** 2; n += 1
    return np.sqrt(d2 / n) if n >= 20 else np.nan


def timing_rms_error(tt, true_t):
    if len(tt) == 0:
        return np.nan
    idx = np.clip(np.searchsorted(true_t, tt), 1, len(true_t) - 1)
    left, right = true_t[idx - 1], true_t[idx]
    near = np.where(np.abs(tt - left) < np.abs(right - tt), left, right)
    return float(np.sqrt(np.mean((tt - near) ** 2)) * 1000)
