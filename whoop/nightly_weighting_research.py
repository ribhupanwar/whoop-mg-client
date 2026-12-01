"""Research candidate, not proprietary WHOOP weights or production metrics."""
from dataclasses import dataclass
import math
from statistics import mean

@dataclass(frozen=True)
class Epoch:
    start: int
    hr: float | None
    rmssd: float | None
    p_deep: float | None
    p_awake: float | None
    quality_ok: bool

@dataclass(frozen=True)
class Night:
    start: int
    end: int
    epochs: tuple[Epoch, ...]
    reference_hrv: float | None
    reference_rhr: float | None
    baseline_hrv: float | None
    baseline_rhr: float | None

def valid(v, lo, hi):
    return v is not None and math.isfinite(v) and lo <= v <= hi

def estimate(night, metric, deep=0., late=0., min_coverage=.5):
    if metric not in ("hrv", "rhr") or not all(math.isfinite(x) and x >= 0 for x in (deep, late)):
        raise ValueError("invalid metric or weights")
    if not 0 < min_coverage <= 1 or night.end-night.start < 30:
        raise ValueError("invalid night or coverage")
    total = (night.end-night.start)//30
    seen, values, weights = set(), [], []
    for e in night.epochs:
        if e.start in seen or e.start < night.start or e.start+30 > night.end or (e.start-night.start)%30:
            raise ValueError("duplicate or unaligned epoch")
        seen.add(e.start)
        if not e.quality_ok or not valid(e.p_awake,0,1) or e.p_awake >= .5:
            continue
        if not valid(e.p_deep,0,1) or e.p_deep+e.p_awake > 1.000001:
            continue
        value = e.rmssd if metric == "hrv" else e.hr
        bounds = (0,300) if metric == "hrv" else (35,220)
        if not valid(value,*bounds):
            continue
        position = (e.start+15-night.start)/(night.end-night.start)
        values.append(value)
        weights.append((1+deep*e.p_deep)*(1+late*position))
    coverage = len(values)/total
    if coverage < min_coverage or not values:
        return None, coverage
    return sum(v*w for v,w in zip(values,weights))/sum(weights), coverage

GRID = ((0,0),(0,1),(1,0),(1,1),(2,1),(2,2))

def benchmark(nights, test_nights, metric):
    """Choose weights on earlier nights; compare on identical held-out nights."""
    if metric not in ("hrv","rhr"):
        raise ValueError("invalid metric")
    ordered = sorted(nights,key=lambda n:n.start)
    if any(a.end>b.start for a,b in zip(ordered,ordered[1:])):
        raise ValueError("overlapping nights")
    if test_nights < 1 or len(ordered)-test_nights < 3:
        raise ValueError("need three training nights and one held-out night")
    bounds = (0,300) if metric == "hrv" else (35,220)
    def paired(group):
        out=[]
        for n in group:
            ref=getattr(n,"reference_"+metric)
            base=getattr(n,"baseline_"+metric)
            if not valid(ref,*bounds) or not valid(base,*bounds):
                continue
            results=[estimate(n,metric,*p) for p in GRID]
            if all(v is not None for v,c in results):
                out.append((ref,base,[v for v,c in results]))
        return out
    train=paired(ordered[:-test_nights])
    test=paired(ordered[-test_nights:])
    if len(train)<3 or not test:
        return {"status":"insufficient_coverage","train_matched":len(train),"test_matched":len(test)}
    best=min(range(len(GRID)),key=lambda i:mean(abs(v[i]-r) for r,b,v in train))
    errors=[v[best]-r for r,b,v in test]
    old=[b-r for r,b,v in test]
    return {"status":"research_only","weights":GRID[best],"train_matched":len(train),
            "test_matched":len(test),"test_total":test_nights,
            "candidate_mae":mean(map(abs,errors)),"baseline_mae":mean(map(abs,old)),
            "candidate_bias":mean(errors),"baseline_bias":mean(old)}
