"""Research-only R21 spectral extension and source-qualified R18 context.
No classifier, sport labels, calorie calculation, BLE or persistence.
"""
from collections import Counter
from dataclasses import dataclass
from functools import lru_cache
import math
import struct

from whoop.accuracy.activity_hybrid import qualified_r21_features

TICK = 32768
MOTION_DOMAIN = "strap-r21-100hz-hybrid-spectral-v27"
CONTEXT_DOMAIN = "strap-r18-exact-clock-summary-context-v27"
BANDS = ((3, 8), (8, 15), (15, 30), (30, 60), (60, 150))
N = 1000
OFFSETS = (20, 220, 420, 632, 832, 1032)


@lru_cache(maxsize=1)
def _spectral_basis():
    # Ten seconds at nominal 100 Hz: frequency resolution 0.1 Hz.
    taper = tuple(.5 - .5*math.cos(2*math.pi*i/(N-1)) for i in range(N))
    return taper, tuple((k, 2*math.cos(2*math.pi*k/N))
                        for k in range(BANDS[0][0], BANDS[-1][1]))


def _group_spectral(group):
    taper, bins = _spectral_basis()
    centered = []
    for axis in group:
        avg = sum(axis)/N
        centered.append(tuple((v-avg)*w for v,w in zip(axis,taper)))
    power = {}
    for k, coefficient in bins:
        total = 0.
        for a in centered:
            prev = prev2 = 0.
            for x in a:
                prev, prev2 = x+coefficient*prev-prev2, prev
            total += max(0., prev*prev+prev2*prev2-coefficient*prev*prev2)
        power[k] = total
    total = sum(power.values())
    if total <= 1e-12:
        return (0.,)*8
    peak = max(power, key=lambda k: (power[k], -k))
    band_fractions = tuple(sum(power[k] for k in range(lo,hi))/total
                           for lo,hi in BANDS)
    return band_fractions+(peak/10, power[peak]/total, math.log1p(total/(N*N)))


def spectral_features(axes):
    """16 features: separate acceleration and gyro groups, summed axis power.

    Five relative bands, dominant frequency, peak fraction and log band energy
    per group. Not vendor preprocessing, not a calibrated repetition count.
    """
    if len(axes)!=6 or any(len(a)!=N or not all(map(math.isfinite,a)) for a in axes):
        return None
    out = _group_spectral(axes[:3])+_group_spectral(axes[3:])
    return out if all(map(math.isfinite,out)) else None


def motion_features(blocks):
    """Reuse the V21/V22 hybrid exactly; append native-rate features."""
    old = qualified_r21_features(blocks)
    if old is None:
        return None
    axes = [[] for _ in OFFSETS]
    for block in blocks:
        for j, offset in enumerate(OFFSETS):
            scale = 1/4096 if j<3 else 2000/32768
            axes[j].extend(x*scale for x in struct.unpack_from("<100h",block,offset))
    extra = spectral_features(axes)
    if extra is None:
        return None
    return old+extra


@dataclass(frozen=True)
class Summary:
    # These flags and the source/clock relationship are the caller's evidence,
    # not assertions inferred from a filename or unscoped database row.
    source: str
    clock: str
    tick: int
    available_tick: int
    source_qualified: bool
    hr_qualified: bool
    hr: float | None
    gait: int | None


def _int(x, lo, hi):
    return type(x) is int and lo<=x<=hi


def _hr(x):
    return type(x) in (float,int) and math.isfinite(x) and 35<=x<=220


def summary_context(start, source, clock, summaries):
    """Exact ten-second Q15 join; no nearest-neighbor or forward filling.

    Availability must already be mapped to the same verified clock by caller.
    This is a conservative research input contract, not a claim that R18/R21
    acquisition clocks in actual captures are aligned or that HR is validated.
    """
    if not isinstance(source,str) or not source or not isinstance(clock,str) or not clock:
        raise ValueError("explicit source and clock required")
    if not _int(start,0,(1<<63)-10*TICK-1):
        raise ValueError("invalid acquisition start")
    expected = set(range(start,start+10*TICK,TICK))
    end = start+10*TICK
    found = {}
    conflicts = set()
    for r in summaries:
        if not isinstance(r,Summary):
            raise ValueError("expected qualified summary records")
        if (r.source!=source or r.clock!=clock or r.source_qualified is not True
                or not _int(r.tick,0,end) or r.tick not in expected
                or not _int(r.available_tick,r.tick,end)):
            continue
        if r.tick in found and found[r.tick]!=r:
            conflicts.add(r.tick)
        else:
            found[r.tick]=r
    for t in conflicts:
        found.pop(t,None)
    ordered = [found[t] for t in sorted(found)]
    hr = [float(r.hr) for r in ordered if r.hr_qualified is True and _hr(r.hr)]
    hr_features = None
    if len(hr)==10:
        avg=sum(hr)/10
        hr_features=(avg,math.sqrt(sum((x-avg)**2 for x in hr)/10),
                     min(hr),max(hr),hr[-1]-hr[0])
    gait = Counter()
    for r in ordered:
        name = ({0:"unknown",1:"walk",2:"run",255:"unavailable"}.get(r.gait,"other")
                if _int(r.gait,0,255) else "missing")
        gait[name]+=1
    # Unknown is a category, never reinterpreted as still/rest.
    gait_features = (tuple(gait[k]/10 for k in
                     ("walk","run","unknown","unavailable","other"))
                     if len(ordered)==10 and not gait["missing"] else None)
    return {"matched":len(ordered),"conflicts":len(conflicts),
            "qualified_hr":len(hr),"hr_features":hr_features,
            "gait_features":gait_features,"gait_counts":dict(gait)}


def window_tick(block):
    _,unix,sub=struct.unpack_from("<IIH",block,3)
    if sub>=TICK:
        raise ValueError("invalid Q15")
    return unix*TICK+sub


def capture_report(rows, source=None, clock=None, summaries=()):
    """Wire existing CRC qualification and strict reference-profile R21 spans.

    The extra strict consecutive record index and fixed metadata policy is
    for this new research arm only; it can exclude interleaved records.
    The V22 original acceptance policy remains untouched. Never export vectors.
    """
    from tools.benchmark_activity_mg_capture import reassemble
    from tools.research.motion_fusion_reference_v30 import qualified_segments
    if (source is None)!=(clock is None):
        raise ValueError("source and clock must be provided together")
    summaries=tuple(summaries)
    if summaries and source is None:
        raise ValueError("summary source/clock required")
    frames=reassemble(rows)
    blocks=[b for _,b in frames if b[:2]==b"\x2b\x15"]
    out={"crc_valid_frames":len(frames),"live_r21_blocks":len(blocks),
         "strict_segments":0,"disjoint_candidates":0,"motion_qualified":0,
         "descriptor_size":48,"summary_matched_rows":0,"summary_conflict_seconds":0,
         "full_hr_context_windows":0,"full_gait_context_windows":0,
         "full_joint_context_windows":0,"classification":"not_run_no_validated_model",
         "workouts_persisted":0}
    # Index only explicit same-source, same-clock rows. Keep conflicts for
    # exact join; avoid repeated scans over a full large summary sidecar.
    index={}
    if summaries:
        for r in summaries:
            if not isinstance(r,Summary):
                raise ValueError("expected summary")
            if r.source==source and r.clock==clock and type(r.tick) is int:
                index.setdefault(r.tick,[]).append(r)
    for segment in qualified_segments(blocks):
        out["strict_segments"]+=1
        for i in range(0,len(segment)-9,10):
            window=segment[i:i+10]
            out["disjoint_candidates"]+=1
            v=motion_features(window)
            if v is None:
                continue
            out["motion_qualified"]+=1
            if source is None:
                continue
            t=window_tick(window[0])
            context=summary_context(t,source,clock,
                (r for tick in range(t,t+10*TICK,TICK) for r in index.get(tick,())))
            out["summary_matched_rows"]+=context["matched"]
            out["summary_conflict_seconds"]+=context["conflicts"]
            hr_ok=context["hr_features"] is not None
            gait_ok=context["gait_features"] is not None
            out["full_hr_context_windows"]+=hr_ok
            out["full_gait_context_windows"]+=gait_ok
            out["full_joint_context_windows"]+=hr_ok and gait_ok
    return out
