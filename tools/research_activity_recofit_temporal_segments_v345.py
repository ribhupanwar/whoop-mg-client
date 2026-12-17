"""V345: research-only seeded decoding of repaired RecoFit evidence.
A repaired cell may extend a set only between two original qualifying
same-class cells. It cannot create a seed, cross a run, or bridge rest.
"""
import numpy as np
from tools import research_activity_recofit_window_v336 as base
from tools import research_activity_recofit_seeded_v342 as seeded

def segments(run,label,policy):
    low,margin,seed,minimum=policy
    rank=np.asarray(run["rank"])
    confidence=np.asarray(run["confidence"])
    margins=np.asarray(run["margin"])
    repaired=np.asarray(run["temporalRepaired"],dtype=bool)
    starts=np.asarray(run["starts"])
    if not all(len(x)==len(rank) for x in (confidence,margins,repaired,starts)):
        raise ValueError("evidence length")
    if len(starts)>1 and np.any(np.diff(starts)!=base.STRIDE):
        raise ValueError("noncontiguous evidence")
    if not np.isfinite(confidence).all() or not np.isfinite(margins).all():
        raise ValueError("nonfinite evidence")
    original=(rank==label)&(confidence>=low)&(margins>=margin)&~repaired
    mask=original.copy()
    for i in range(1,len(rank)-1):
        if repaired[i] and rank[i]==label and confidence[i]>=low and original[i-1] and original[i+1]:
            mask[i]=True
    edges=np.flatnonzero(np.diff(np.r_[False,mask,False].astype(np.int8)))
    out=[]
    ts=run["times"]
    for i,j in edges.reshape(-1,2):
        if j-i<minimum or not np.any(original[i:j]&(confidence[i:j]>=seed)):
            continue
        lo=int(starts[i]+base.WINDOW//2-base.STRIDE//2)
        hi=int(starts[j-1]+base.WINDOW//2+base.STRIDE//2)
        out.append({"start":float(ts[lo]),"end":float(ts[hi-1]+.02),"label":str(label),
                    "raw":run["rows"][lo:hi],"runStart":float(ts[0]),"runEnd":float(ts[-1]+.02),
                    "repairedCells":int(repaired[i:j].sum())})
    return out

def collect(sessions,targets,gates,minimum,policies):
    result=[]
    for s in sessions:
        pred=[]
        for r in s["runs"]:
            # Restore baseline rank, confidence and margin for all noncandidate labels.
            # Callers must supply original evidence from the unchanged baseline.
            original=r["baselineEvidence"]
            pred.extend(a for a in base.segments(original,targets,gates,minimum) if a["label"] not in policies)
            for label in sorted(set(r["rank"])&policies.keys()):
                pred.extend(segments(r,label,policies[label]))
        result.append(seeded.annotate(s,pred,targets))
    return result
