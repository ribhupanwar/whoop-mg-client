"""V5 offline shadow estimators. No production scores, BLE or cloud access.

Lomb-Scargle-inspired floating-mean least-squares spectrum on irregular beat
times; adaptive local artifact *flags*, not the full Lipponen-Tarvainen
correction algorithm. No invented intervals or physiological calibration.
All thresholds below are research gates, not WHOOP coefficients.
"""
from __future__ import annotations

from dataclasses import dataclass
from math import cos, isfinite, pi, sin, sqrt
from statistics import median


@dataclass(frozen=True)
class Beat:
    end_s: float
    rr_ms: float


@dataclass(frozen=True)
class RRQuality:
    flags: tuple[str | None, ...]
    clean_pairs: int
    rmssd_ms: float | None


def rr_quality(beats: list[Beat]) -> RRQuality:
    """Flag possible artifacts; never join differences across rejected beats."""
    flags = []
    for i, beat in enumerate(beats):
        rr = beat.rr_ms
        if not isfinite(beat.end_s) or not isfinite(rr) or not 300 <= rr <= 2000:
            flags.append("invalid")
            continue
        neighbors = [b.rr_ms for j, b in enumerate(beats[max(0, i-5):i+6], max(0, i-5))
                     if i != j and isfinite(b.rr_ms) and 300 <= b.rr_ms <= 2000
                     and isfinite(b.end_s) and abs(b.end_s-beat.end_s) <= 10]
        if len(neighbors) < 4:
            flags.append("insufficient_context")
            continue
        center = median(neighbors)
        mad = median(abs(v-center) for v in neighbors)
        limit = max(100.0, 0.15*center, 4*1.4826*mad)
        if abs(rr-center) <= limit:
            flags.append(None)
        elif 1.8 <= rr/center <= 2.2:
            flags.append("possible_missed_beat")
        elif 0.35 <= rr/center <= 0.65:
            flags.append("possible_extra_beat")
        else:
            flags.append("local_outlier")
    diffs = []
    for i in range(1, len(beats)):
        a, b = beats[i-1], beats[i]
        elapsed = b.end_s-a.end_s
        if flags[i-1] is None and flags[i] is None and elapsed > 0 and abs(elapsed-b.rr_ms/1000) <= 0.15:
            diffs.append((b.rr_ms-a.rr_ms)**2)
    return RRQuality(tuple(flags), len(diffs),
                     sqrt(sum(diffs)/len(diffs)) if len(diffs) >= 20 else None)


@dataclass(frozen=True)
class RSAWindow:
    start_s: float
    beats: int
    clean_beats: int
    rpm: float | None
    explained_fraction: float | None
    reason: str | None


def irregular_rsa_window(beats: list[Beat], start_s: float) -> RSAWindow:
    """60-second spectrum with actual or explicitly reconstructed beat times."""
    end_s = start_s+60
    rows = [b for b in beats if start_s <= b.end_s < end_s]
    n = len(rows)
    def reject(reason, clean=0, strength=None):
        return RSAWindow(start_s, n, clean, None, strength, reason)
    if n < 30 or any(not isfinite(b.rr_ms) or not isfinite(b.end_s) for b in rows):
        return reject("insufficient or invalid beats")
    if any(b.end_s <= a.end_s for a,b in zip(rows,rows[1:])):
        return reject("nonmonotonic or duplicate beat time")
    # Interval duration, wall clock and continuity are separate checks.
    span = rows[-1].end_s-rows[0].end_s
    duration = sum(b.rr_ms for b in rows)/1000
    if span < 48 or not 48 <= duration <= 63 or abs(duration-span-rows[0].rr_ms/1000) > 2:
        return reject("insufficient wall-clock coverage")
    if any(b.end_s-a.end_s > 3 or abs(b.end_s-a.end_s-b.rr_ms/1000) > 0.25
           for a,b in zip(rows,rows[1:])):
        return reject("discontinuous beat timing")
    quality = rr_quality(rows)
    clean = [b for b,flag in zip(rows, quality.flags) if flag is None]
    if len(clean) < max(30, 0.8*n):
        return reject("insufficient artifact-free beats", len(clean))
    ts = [b.end_s-start_s for b in clean]
    y = [b.rr_ms for b in clean]
    mt, my = sum(ts)/len(ts), sum(y)/len(y)
    t = [v-mt for v in ts]
    xx = sum(v*v for v in t)
    if xx <= 0:
        return reject("invalid time span", len(clean))
    slope = sum(a*(b-my) for a,b in zip(t,y))/xx
    z = [b-my-slope*a for a,b in zip(t,y)]
    variance = sum(v*v for v in z)
    if variance/len(z) < 1:
        return reject("no measurable modulation", len(clean))
    # Floating-mean harmonic regression; centering both basis functions makes
    # the intercept free. No regular-grid interpolation or gap compression.
    powers = []
    for k in range(20, 101):
        f = k/200
        c = [cos(2*pi*f*v) for v in t]
        s = [sin(2*pi*f*v) for v in t]
        mc, ms = sum(c)/len(c), sum(s)/len(s)
        c, s = [v-mc for v in c], [v-ms for v in s]
        cc, ss = sum(v*v for v in c), sum(v*v for v in s)
        cs = sum(a*b for a,b in zip(c,s))
        yc, ys = sum(a*b for a,b in zip(z,c)), sum(a*b for a,b in zip(z,s))
        det = cc*ss-cs*cs
        if det > 1e-9:
            power = (ss*yc*yc-2*cs*yc*ys+cc*ys*ys)/det/variance
            powers.append((f, max(0.0, min(1.0,power))))
    if not powers:
        return reject("no valid spectrum", len(clean))
    peak, strength = max(powers, key=lambda p:p[1])
    ceiling = min(0.5, 500/median(y))
    competitor = max((p for f,p in powers if abs(f-peak)>=0.05), default=0)
    if not 8 <= peak*60 <= 25 or peak > ceiling:
        return reject("out-of-band dominant peak",len(clean),strength)
    if strength < 0.25 or competitor >= 0.8*strength:
        return reject("weak or ambiguous spectrum",len(clean),strength)
    return RSAWindow(start_s,n,len(clean),round(peak*60,1),strength,None)


@dataclass(frozen=True)
class NightRSA:
    attempts: int
    agreeing: int
    rpm: float | None
    windows: tuple[RSAWindow, ...]
    time_source: str


def nightly_irregular_rsa(beats: list[Beat], start_s: int, end_s: int, *,
                          time_source: str) -> NightRSA:
    if time_source not in ("observed_beat_time", "reconstructed_v18"):
        raise ValueError("explicit beat-time provenance required")
    if not 0 < end_s-start_s <= 86400:
        raise ValueError("invalid night bounds")
    # Bin once; count ALL complete minutes, even missing ones. Do not let a
    # handful of accepted windows masquerade as a complete nightly estimate.
    buckets: dict[int,list[Beat]] = {}
    for beat in beats:
        if isfinite(beat.end_s) and start_s <= beat.end_s < end_s:
            buckets.setdefault(int((beat.end_s-start_s)//60), []).append(beat)
    windows = tuple(irregular_rsa_window(buckets.get(i,[]),start_s+60*i)
                    for i in range((end_s-start_s)//60))
    rates = [w.rpm for w in windows if w.rpm is not None]
    agreeing = [r for r in rates if abs(r-median(rates)) <= 2] if rates else []
    accepted = len(agreeing)>=5 and 2*len(agreeing)>=len(windows)
    return NightRSA(len(windows),len(agreeing),
                    round(median(agreeing),1) if accepted else None,windows,time_source)


def reconstruct_v18_beats(samples) -> list[Beat]:
    """Conservative research adapter for existing V18 RR segments.

    V18 provides record seconds, not native beat-end timestamps. Reject
    segments whose cumulative RR drifts >2 s from the record clock; retain
    gaps as gaps. Never concatenate elapsed time across segments.
    """
    from .health import _rr_segments
    output = []
    for seg in _rr_segments(samples):
        if not seg:
            continue
        start = seg[0][0]
        elapsed = 0.0
        candidate = []
        valid = True
        for i,(unix,rr) in enumerate(seg):
            elapsed += rr/1000
            candidate.append(Beat(start+elapsed,rr))
            if i+1 == len(seg) or seg[i+1][0] != unix:
                if abs(start+elapsed-(unix+1)) > 2:
                    valid = False
                    break
        if valid:
            output.extend(candidate)
    return sorted(output,key=lambda b:b.end_s)


@dataclass(frozen=True)
class PairedErrors:
    reference_nights: int
    common_nights: int
    baseline_mae: float | None
    candidate_mae: float | None
    baseline_coverage: float
    candidate_coverage: float


def paired_errors(reference: dict[str,float], baseline: dict[str,float],
                  candidate: dict[str,float]) -> PairedErrors:
    """Identical date-keyed holdout comparison. Missingness is not imputed."""
    def valid(values):
        return {k:v for k,v in values.items() if v is not None and isfinite(v)}
    ref, old, new = map(valid,(reference,baseline,candidate))
    keys = sorted(ref.keys() & old.keys() & new.keys())
    n = len(ref)
    return PairedErrors(n,len(keys),
        sum(abs(ref[k]-old[k]) for k in keys)/len(keys) if keys else None,
        sum(abs(ref[k]-new[k]) for k in keys)/len(keys) if keys else None,
        len(ref.keys() & old.keys())/n if n else 0,
        len(ref.keys() & new.keys())/n if n else 0)
