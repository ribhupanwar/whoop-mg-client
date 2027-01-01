"""V349-V354 research-only cycle candidates and conservative workout summaries.
Input six-axis 50 Hz samples, with no assumed device-specific units.
No production inference or calorie estimates.
"""
import numpy as np

def excursion_count(signal):
    """Count alternating completed signed lobes; decline incomplete pairs."""
    scale=float(np.quantile(np.abs(signal),.9))
    if scale<=1e-9:return None
    enter=.5*scale; release=.35*scale
    lobes=[]; side=0; ready=False; start=0
    for i,value in enumerate(signal):
        if side and side*value<=release:
            lobes.append((side,start,i));side=0;ready=True
        if not side:
            if abs(value)<=release:ready=True
            if ready and abs(value)>=enter:
                side=1 if value>0 else -1;start=i;ready=False
    if side or len(lobes)<4 or len(lobes)%2:return None
    if any(a[0]==b[0] or b[1]-a[2]>30 for a,b in zip(lobes,lobes[1:])):return None
    if any(not 5<=b[2]-a[1]<=60 for a,b in zip(lobes[::2],lobes[1::2])):return None
    return len(lobes)//2


def cycle_candidates(raw):
    a=np.asarray(raw,dtype=float)
    if a.ndim!=2 or a.shape[1]!=6 or not np.isfinite(a).all() or not 250<=len(a)<=15000:
        return {}
    n=len(a)//5
    a=a[:n*5].reshape(n,5,6).mean(axis=1)
    result={}
    for name,block in (("accel",a[:,:3]),("gyro",a[:,3:])):
        centered=block-np.median(block,axis=0)
        for mode,signal in (("norm",np.linalg.norm(centered,axis=1)),("principal",centered@np.linalg.svd(centered,full_matrices=False)[2][0])):
            signal=signal-np.mean(signal)
            power=float(signal@signal)
            if power<=1e-12:continue
            if mode=="principal":
                count=excursion_count(signal)
                if count is not None:
                    result[name+"_excursion"]={"count":count,"method":"signed_excursion_pairs"}
            lo,hi=8,min(60,len(signal)//3)
            if hi<=lo:continue
            corr=np.array([np.dot(signal[:-k],signal[k:])/power for k in range(lo,hi+1)])
            peaks=[i for i in range(1,len(corr)-1) if corr[i]>=corr[i-1] and corr[i]>corr[i+1] and corr[i]>=.35]
            if not peaks:continue
            i=max(peaks,key=lambda j:corr[j])
            lag=lo+i
            count=int(round(len(signal)/lag))
            if count>=2:
                result[name+"_"+mode]={"count":count,"periodSeconds":lag/10,"periodicity":float(corr[i])}
    return result

def summarize(sets,covered_runs):
    """Rest is only a covered inter-set gap, not a physiological rest claim."""
    ordered=sorted(sets,key=lambda x:x["start"])
    runs=sorted(covered_runs)
    if any(b<=a for a,b in runs) or any(b["start"]<a["end"] for a,b in zip(ordered,ordered[1:])):
        raise ValueError("invalid or overlapping intervals")
    if any(s["end"]<=s["start"] or not any(a<=s["start"] and b>=s["end"] for a,b in runs) for s in ordered):
        raise ValueError("set outside coverage")
    gaps=[]
    for a,b in zip(ordered,ordered[1:]):
        start,end=a["end"],b["start"]
        if end>start:
            gaps.append({"start":start,"end":end,"kind":"coveredInterSetGap" if any(x<=start and y>=end for x,y in runs) else "unknownCoverage"})
    return {"sets":len(ordered),"activeSeconds":sum(s["end"]-s["start"] for s in ordered),
            "observedSpanSeconds":ordered[-1]["end"]-ordered[0]["start"] if ordered else 0,
            "gaps":gaps,"productionEligible":False}
