"""Research-only domain-specific classifier and V27 capture connection.
No bundled model, confidence probabilities, native caller or workout writes.
"""
from collections import Counter
from dataclasses import dataclass
import math

from whoop.accuracy.activity_hybrid import R21_HYBRID_DOMAIN, qualified_r21_features
from whoop.accuracy.activity_sensor_fusion_v27 import (
    MOTION_DOMAIN, Summary, TICK, motion_features, summary_context, window_tick,
)

JOINT_DOMAIN = "strap-r21-r18-100hz-exact-clock-joint-v28"
DSADS_DOMAIN = "dsads-right-arm-25hz-five-second-hybrid-v1"
WIDTH = {R21_HYBRID_DOMAIN:32, MOTION_DOMAIN:48, JOINT_DOMAIN:58, DSADS_DOMAIN:32}
MG_DOMAINS = (R21_HYBRID_DOMAIN, MOTION_DOMAIN, JOINT_DOMAIN)


def valid_vector(v, domain):
    return (domain in WIDTH and isinstance(v,(tuple,list)) and len(v)==WIDTH[domain]
            and all(type(x) in (int,float) and -1e6<=x<=1e6 for x in v))


def mean(v):
    return math.fsum(v)/len(v)


@dataclass(frozen=True)
class Example:
    participant: str
    domain: str
    placement: str
    label: str | None  # None is a labeled non-target, not a missing label.
    values: tuple


@dataclass(frozen=True)
class Decision:
    label: str | None
    reason: str


@dataclass(frozen=True)
class Gate:
    max_distance: float
    min_margin: float
    support: int
    participants: int


@dataclass(frozen=True)
class Model:
    domain: str
    placement: str
    labels: tuple
    center: tuple
    scale: tuple
    pools: tuple
    k: int
    gates: tuple
    training_ids: frozenset
    calibration_ids: frozenset

    def rank(self, values):
        z=tuple((v-m)/s for v,m,s in zip(values,self.center,self.scale))
        scores=[]
        for label,pool in zip(self.labels,self.pools):
            d=sorted(mean([(a-b)**2 for a,b in zip(z,row)]) for row in pool)
            scores.append((mean(d[:self.k]),label))
        scores.sort()
        first,label=scores[0]
        second=scores[1][0]
        return label,first,(second-first)/max(second,1e-12)

    def decide(self, values, domain, placement):
        if domain!=self.domain or placement!=self.placement:
            return Decision(None,"domain_or_placement_mismatch")
        if not valid_vector(values,domain):
            return Decision(None,"invalid_descriptor")
        label,distance,margin=self.rank(values)
        gate=dict(self.gates).get(label)
        if (gate is None or margin<=0 or distance>gate.max_distance or
                margin<gate.min_margin):
            return Decision(None,"abstained")
        return Decision(label,"accepted")


def _check(rows,domain,placement):
    if domain not in WIDTH or not isinstance(placement,str) or not placement.strip():
        raise ValueError("explicit supported domain and placement required")
    if not rows or len(rows)>20000:
        raise ValueError("empty or oversized research cohort")
    for r in rows:
        if (not isinstance(r,Example) or not isinstance(r.participant,str) or not r.participant.strip()
                or r.domain!=domain or r.placement!=placement or not valid_vector(r.values,domain)
                or (r.label is not None and (not isinstance(r.label,str) or not r.label.strip()))):
            raise ValueError("invalid example or incompatible domain")
    return frozenset(r.participant for r in rows)


def _gate(scored,label):
    correct=[(r,d,m) for r,y,d,m in scored if y==label and r.label==label and m>0]
    errors=[(d,m) for r,y,d,m in scored if y==label and r.label!=label and m>0]
    if len(correct)<3:
        return None
    best=None
    for distance in sorted({d for _,d,_ in correct}):
        error_margin=max((m for d,m in errors if d<=distance),default=0.)
        accepted=[(r,m) for r,d,m in correct if d<=distance and m>error_margin]
        people=len({r.participant for r,_ in accepted})
        if len(accepted)<3 or people<2:
            continue
        margin=min(m for _,m in accepted)
        key=(len(accepted),people,-distance,margin)
        if best is None or key>best[0]:
            best=key,Gate(distance,margin,len(accepted),people)
    return None if best is None else best[1]


def fit(training,calibration,domain,placement):
    """Train-only scaling and neighbor pools; held-person calibration only.

    Candidate k is selected by macro correct acceptance; calibration includes
    labeled non-targets. Every accepted class requires >=3 correct calibration
    windows across >=2 people and zero incorrect accepted calibration rows.
    """
    training,calibration=tuple(training),tuple(calibration)
    train_ids=_check(training,domain,placement)
    cal_ids=_check(calibration,domain,placement)
    if len(train_ids)<3 or len(cal_ids)<2 or train_ids&cal_ids:
        raise ValueError("participant separation/support required")
    if any(r.label is None for r in training) or not any(r.label is None for r in calibration):
        raise ValueError("known training and explicit calibration non-targets required")
    labels=tuple(sorted({r.label for r in training}))
    if (len(labels)<2 or {r.label for r in calibration if r.label is not None}!=set(labels)
            or any(len({r.participant for r in training if r.label==y})<3 for y in labels)):
        raise ValueError("class coverage required in both cohorts")
    center=tuple(mean([r.values[i] for r in training]) for i in range(WIDTH[domain]))
    scale=tuple(max(1e-6,math.sqrt(mean([(r.values[i]-m)**2 for r in training])))
                for i,m in enumerate(center))
    pools=tuple(tuple(tuple((x-m)/s for x,m,s in zip(r.values,center,scale))
                      for r in training if r.label==y) for y in labels)
    totals=Counter(r.label for r in calibration)
    best=None
    for k in (1,3,5):
        if any(len(pool)<k for pool in pools):
            continue
        args=(domain,placement,labels,center,scale,pools,k)
        ranker=Model(*args,(),train_ids,cal_ids)
        scored=[(r,*ranker.rank(r.values)) for r in calibration]
        gates=tuple((y,g) for y in labels if (g:=_gate(scored,y)) is not None)
        candidate=Model(*args,gates,train_ids,cal_ids)
        accepted=Counter()
        for r in calibration:
            d=candidate.decide(r.values,domain,placement)
            if d.label is not None:
                if d.label!=r.label:
                    raise ValueError("incorrect calibration acceptance")
                accepted[d.label]+=1
        key=(mean([accepted[y]/totals[y] for y in labels]),-k)
        if best is None or key>best[0]:
            best=key,candidate
    return best[1]


def evaluate(model,examples):
    rows=tuple(examples)
    ids=_check(rows,model.domain,model.placement)
    if ids&(model.training_ids|model.calibration_ids):
        raise ValueError("held-out participants overlap")
    if any(r.label is not None and r.label not in model.labels for r in rows):
        raise ValueError("unmodeled target; use explicit non-target label")
    out=Counter(known=0,correct=0,wrong_accepted=0,known_abstained=0,
                non_target=0,non_target_rejected=0)
    for r in rows:
        p=model.decide(r.values,r.domain,r.placement).label
        if r.label is None:
            out["non_target"]+=1;out["non_target_rejected"]+=p is None
        else:
            out["known"]+=1;out["correct"]+=p==r.label
            out["wrong_accepted"]+=p is not None and p!=r.label
            out["known_abstained"]+=p is None
    return dict(out)


def descriptor(blocks,domain,*,source=None,clock=None,summaries=()):
    """Explicit route; no implicit fallback or context imputation."""
    if domain==R21_HYBRID_DOMAIN:
        return qualified_r21_features(blocks)
    if domain not in (MOTION_DOMAIN,JOINT_DOMAIN):
        raise ValueError("not an MG descriptor domain")
    motion=motion_features(blocks)
    if motion is None or domain==MOTION_DOMAIN:
        return motion
    if source is None or clock is None:
        return None
    c=summary_context(window_tick(blocks[0]),source,clock,summaries)
    if c["hr_features"] is None or c["gait_features"] is None:
        return None
    return motion+c["hr_features"]+c["gait_features"]


def capture_replay(rows,domain,placement,*,model=None,source=None,clock=None,summaries=()):
    """Aggregate CRC-to-model wiring, offline only; caller establishes capture identity."""
    from tools.benchmark_activity_mg_capture import reassemble
    from tools.research.motion_fusion_reference_v30 import qualified_segments
    if domain not in MG_DOMAINS or not isinstance(placement,str) or not placement.strip():
        raise ValueError("explicit MG domain and placement required")
    if model is not None and (not isinstance(model,Model) or model.domain!=domain or model.placement!=placement):
        raise ValueError("incompatible model")
    if (source is None)!=(clock is None):
        raise ValueError("source and clock required together")
    index={}
    for r in summaries:
        if not isinstance(r,Summary):
            raise ValueError("expected summary")
        if source is None:
            raise ValueError("summary source/clock required")
        if r.source==source and r.clock==clock and type(r.tick) is int:
            index.setdefault(r.tick,[]).append(r)
    frames=reassemble(rows)
    blocks=[b for _,b in frames if b[:2]==b"\x2b\x15"]
    out=Counter(crc_valid_frames=len(frames),live_r21_blocks=len(blocks),
                windows=0,descriptor_qualified=0,descriptor_missing=0,no_model=0,
                inferred=0,accepted=0,abstained=0,workouts_persisted=0)
    for segment in qualified_segments(blocks):
        for i in range(0,len(segment)-9,10):
            window=segment[i:i+10];t=window_tick(window[0]);out["windows"]+=1
            vector=descriptor(window,domain,source=source,clock=clock,
                summaries=(r for tick in range(t,t+10*TICK,TICK) for r in index.get(tick,())))
            if vector is None or not valid_vector(vector,domain):
                out["descriptor_missing"]+=1;continue
            out["descriptor_qualified"]+=1
            if model is None:
                out["no_model"]+=1;continue
            decision=model.decide(vector,domain,placement)
            out["inferred"]+=1
            out["accepted" if decision.label is not None else "abstained"]+=1
    return dict(out)
