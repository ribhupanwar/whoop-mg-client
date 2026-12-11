#!/usr/bin/env python3
"""Baseline-vs-candidate respiratory beat-segment replay (NON-NATIVE).

A line-for-line Python port of ios/Strap/Analysis/Respiration.swift used to
compare the segmenter at PR #543 head 93b3f7d ("baseline") with the corrected
last-valid-beat segmenter ("candidate") on one STRAP sensor export CSV, i.e. the
schema read by tools/replay_sleep_export.swift (unix, heart_rate_bpm, rr_ms with
pipe-delimited values, dynamic_accel_g, skin_temp_c).

This is NOT a native Swift execution and NOT clinical validation. It exists so
the logic can be exercised and diffed without Xcode. The authoritative checks are
the XCTest suites run on macOS CI. Keep it in step with Respiration.swift.

Usage:
    python3 tools/respiration_continuity.py EXPORT.csv [--start UNIX] [--end UNIX]
"""
import argparse, csv, json, sys
import math, statistics
RES=4.0; DETREND=8.0; MINPEAK=2.5; WINDOW=300.0; GAP=3.0
MINBI=2.5; MAXBI=10.0; BAND=0.4; PMIN=8.0; PMAX=25.0; MINBEATS=30; MINCOV=0.80; AGREE=2.0
MINRR,MAXRR=200,3000; LOW_HR_EMPTY_BRIDGE_MAX_BPM=60

class S:  # V18Sample subset
    def __init__(s,unix,rr,hr=60,motion=0.01,temp=None):
        s.unix=unix; s.rr=list(rr); s.hr=hr; s.motion=motion; s.temp=temp
    @property
    def wearing(s):
        if s.hr<=0: return False
        if s.temp is not None and -20<=s.temp<25 and s.temp!=0 and s.motion is not None and 0<=s.motion<0.005: return False
        return True

def prefer(c,e):
    v=lambda r:sum(MINRR<=x<=MAXRR for x in r)
    if v(c)!=v(e): return v(c)>v(e)
    return (len(c)-v(c))<(len(e)-v(e))

def dedupe(samples):
    u={}
    for s in samples:
        if s.unix in u and not prefer(s.rr,u[s.unix].rr): continue
        u[s.unix]=s
    return sorted(u.values(),key=lambda s:s.unix)

def segments_old(samples):  # code at 93b3f7d
    segs=[];cur=[];last=None;span=0.0
    for s in dedupe(samples):
        m=s.motion
        if not(s.wearing and m is not None and math.isfinite(m) and 0<=m<=0.10):
            if cur: segs.append(cur); cur=[]
            last=None;span=0.0;continue
        rr=[x for x in s.rr if MINRR<=x<=MAXRR]
        if last is not None:
            if s.unix<=last or (s.unix-last)-span>GAP:
                if cur: segs.append(cur)
                cur=[]
        cur+= [(s.unix,x) for x in rr]
        last=s.unix; span=sum(rr)/1000.0
    if cur: segs.append(cur)
    return segs

def segments_pr543_unconditional(samples):  # PR #543 pre-guard (unconditional empty-RR bridge)
    segs=[];cur=[];anchor=None;aspan=0.0
    def close():
        nonlocal cur,anchor,aspan
        if cur: segs.append(cur)
        cur=[];anchor=None;aspan=0.0
    for s in dedupe(samples):
        m=s.motion
        if not(s.wearing and m is not None and math.isfinite(m) and 0<=m<=0.10):
            close();continue
        rr=[x for x in s.rr if MINRR<=x<=MAXRR]
        if not rr:
            if s.rr: close()
            continue
        if anchor is not None:
            if s.unix<=anchor or (s.unix-anchor)-aspan>GAP: close()
        cur+=[(s.unix,x) for x in rr]
        anchor=s.unix; aspan=sum(rr)/1000.0
    if cur: segs.append(cur)
    return segs

def segments_new(samples):
    segs=[];cur=[];anchor=None;aspan=0.0
    def close():
        nonlocal cur,anchor,aspan
        if cur: segs.append(cur)
        cur=[];anchor=None;aspan=0.0
    for s in dedupe(samples):
        m=s.motion
        if not(s.wearing and m is not None and math.isfinite(m) and 0<=m<=0.10):
            close();continue
        rr=[x for x in s.rr if MINRR<=x<=MAXRR]
        if not rr:
            if s.rr or s.hr > LOW_HR_EMPTY_BRIDGE_MAX_BPM: close()
            continue
        if anchor is not None:
            if s.unix<=anchor or (s.unix-anchor)-aspan>GAP: close()
        cur+=[(s.unix,x) for x in rr]
        anchor=s.unix; aspan=sum(rr)/1000.0
    if cur: segs.append(cur)
    return segs

def resample(times,values):
    dt=1.0/RES; count=int(times[-1]/dt)+1; grid=[]; seg=0
    for i in range(count):
        t=i*dt
        while seg<len(times)-2 and times[seg+1]<t: seg+=1
        t0=times[seg];t1=times[seg+1];v0=values[seg];v1=values[seg+1]
        grid.append(v0 if t1<=t0 else v0+min(max((t-t0)/(t1-t0),0.0),1.0)*(v1-v0))
    return grid

def detrend(v):
    half=max(1,int(round(DETREND*RES/2.0))); out=[]
    for i in range(len(v)):
        lo=max(0,i-half);hi=min(len(v)-1,i+half);w=v[lo:hi+1]
        out.append(v[i]-sum(w)/len(w))
    return out

def peaks(v,md):
    if len(v)<3: return []
    c=[i for i in range(1,len(v)-1) if v[i]>0 and v[i]>v[i-1] and v[i]>=v[i+1]]
    o=sorted(c,key=lambda i:(-v[i],i)); kept=[]
    for i in o:
        if all(abs(i-k)>=md for k in kept): kept.append(i)
    return sorted(kept)

def window_rates(d):
    md=max(2,int(round(MINPEAK*RES))); ws=max(md*3,int(round(WINDOW*RES))); dt=1/RES; rates=[]; st=0
    while st<len(d):
        w=d[st:min(st+ws,len(d))]; st+=ws
        if len(w)<int(WINDOW*RES/2.0): continue
        p=peaks(w,md)
        if len(p)<3: continue
        iv=[(p[i]-p[i-1])*dt for i in range(1,len(p))]
        iv=[x for x in iv if MINBI<=x<=MAXBI]
        if len(iv)<2: continue
        med=statistics.median(iv)
        if med<=0: continue
        an=[x for x in iv if abs(x-med)<=BAND*med]
        mi=statistics.mean(an) if an else med
        if mi>0: rates.append(60.0/mi)
    return rates

def spectral(d,med_rr):
    ceil=min(0.50,0.5/med_rr) if med_rr>0 else 0.50
    if not ceil>0.16: return []
    ws=int(round(WINDOW*RES)); ms=int(round(WINDOW*RES/2.0)); rates=[]; st=0
    while st<len(d):
        end=min(st+ws,len(d)); n=end-st; base=st; st+=ws
        if n<ms: continue
        den=max(1,n-1)
        w=[d[base+i]*0.5*(1-math.cos(2*math.pi*i/den)) for i in range(n)]
        best=-1.0;bf=0.0;tot=0.0;bins=0;f=0.05
        while f<=ceil+1e-6:
            om=2*math.pi*f/RES;cw=math.cos(om);sw=math.sin(om);co=2*cw;s1=s2=0.0
            for x in w:
                s0=x+co*s1-s2;s2=s1;s1=s0
            re=s1-s2*cw;im=s2*sw;pw=re*re+im*im
            tot+=pw;bins+=1
            if pw>best: best=pw;bf=f
            f+=0.005
        mp=tot/bins if bins else 0
        if mp>0 and best/mp>=2.0 and bf*60>=PMIN and bf*60<=PMAX and bf+0.005<=ceil+1e-6:
            rates.append(bf*60.0)
    return rates

def estimate(samples, segfn=segments_new):
    segs=segfn(samples); total=sum(len(s) for s in segs)
    if total<MINBEATS: return dict(rpm=None,reason="needs at least 30",beats=total,windows=0)
    rates=[];srates=[];over=under=att=0
    for seg in segs:
        if len(seg)<MINBEATS: continue
        span=seg[-1][0]-seg[0][0]+1; bs=sum(r for _,r in seg)/1000
        if bs>span*1.05: over+=1;continue
        if bs<span*MINCOV: under+=1;continue
        t=[];e=0.0
        for _,r in seg: e+=r/1000.0;t.append(e)
        if t[-1]<WINDOW/2.0: continue
        grid=resample(t,[r for _,r in seg])
        if len(grid)<8: continue
        d=detrend(grid); wsm=int(round(WINDOW*RES)); msm=int(round(WINDOW*RES/2.0))
        att+=len(d)//wsm
        if len(d)%wsm>=msm: att+=1
        if statistics.pstdev(d)<=1e-9: continue
        med=statistics.median([r/1000 for _,r in seg])
        srates+=spectral(d,med); rates+=window_rates(d)
    if srates:
        c=statistics.median(srates); ag=sum(abs(x-c)<=AGREE for x in srates)
        corr=bool(rates) and abs(statistics.median(rates)-c)<=AGREE
        if not(ag*2>=att and (len(srates)>=3 or corr)):
            return dict(rpm=None,reason="Insufficient RSA consensus %d/%d"%(ag,att),beats=total,windows=len(srates))
    if not srates:
        return dict(rpm=None,reason="no usable RSA (over=%d under=%d att=%d)"%(over,under,att),beats=total,windows=0)
    m=statistics.median(srates)
    if not(PMIN<=m<=PMAX): return dict(rpm=None,reason="outside band %.1f"%m,beats=total,windows=len(srates))
    return dict(rpm=round(m,1),reason=None,beats=total,windows=len(srates))

def gen(duration,mean_rr,mod,bpm,motion=0.01,start=0):
    """Cumulative beat times -> one record per second, empty seconds included."""
    per={};t=0.0
    while True:
        rr=int(round(mean_rr+mod*math.sin(2*math.pi*(bpm/60.0)*t)))
        t+=rr/1000.0
        if t>=duration: break
        per.setdefault(int(math.floor(t)),[]).append(rr)
    hr=int(round(60000.0/mean_rr))
    return [S(start+s,per.get(s,[]),hr=hr,motion=motion) for s in range(duration)]


def _num(v, cast=float):
    try:
        return cast(v) if v not in (None, "") else None
    except ValueError:
        return None


def load_export(path, start=None, end=None):
    rows = []
    with open(path, newline="", encoding="utf-8") as handle:
        for rec in csv.DictReader(handle):
            unix = _num(rec.get("unix"), int)
            if unix is None or (start is not None and unix < start) or (end is not None and unix >= end):
                continue
            rr = [int(x) for x in (rec.get("rr_ms") or "").split("|") if x.strip().lstrip("-").isdigit()]
            rows.append(S(unix, rr, hr=_num(rec.get("heart_rate_bpm"), int) or 0,
                          motion=_num(rec.get("dynamic_accel_g")), temp=_num(rec.get("skin_temp_c"))))
    return rows


def summarize(rows, segfn):
    segs = segfn(rows)
    est = estimate(rows, segfn)
    return {"segments": len(segs), "beats": sum(len(s) for s in segs),
            "segment_seconds": [s[-1][0] - s[0][0] + 1 for s in segs],
            "estimate_rpm": est["rpm"], "windows": est["windows"], "reason": est["reason"]}


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("export")
    ap.add_argument("--start", type=int)
    ap.add_argument("--end", type=int)
    args = ap.parse_args(argv)
    rows = load_export(args.export, args.start, args.end)
    out = {"native": False, "records": len(rows),
           "empty_rr_records": sum(1 for r in rows if not r.rr),
           "baseline_93b3f7d": summarize(rows, segments_old),
           "candidate": summarize(rows, segments_new)}
    json.dump(out, sys.stdout, indent=2)
    print()


if __name__ == "__main__":
    main()
