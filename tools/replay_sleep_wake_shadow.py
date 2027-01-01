#!/usr/bin/env python3
"""Local-only replay of a locked terminal-wake shadow cohort.

Pair JSON is a private list of rows with a/z reference Unix bounds, s/e
baseline detector Unix bounds, partition (development/heldout), and ref totals
(tib, total_sleep, awake, light, deep, rem, minutes). All bounds are half-open.
Pair inclusion and the candidate source must be frozen before evaluation.
This tool never exports raw records or emits identifiers or individual nights.
"""
import argparse
from collections import Counter, defaultdict
from hashlib import sha256
import json
from math import isfinite
from pathlib import Path
import sqlite3
from statistics import mean
import sys

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))

from whoop.health import SleepPeriod
from whoop.records import RecordHeader, V18Sample
from whoop.sleep_stage import stage_sleep, stage_sleep_shadow, SleepStageShadowOptions
from whoop.sleep_wake_shadow import WakeRow, evaluate_end, stage_support

REF_KEYS = ("total_sleep","tib","awake","light","deep","rem")


def inputs(raw):
    cohort=json.loads(raw)
    if not isinstance(cohort,list) or not cohort or len(cohort)>800:
        raise ValueError("cohort must be one to 800 frozen entries")
    seen=set()
    part="development"
    greatest=None
    for row in cohort:
        a,z,s,e=(row[k] for k in ("a","z","s","e"))
        if (any(type(n) is not int for n in (a,z,s,e)) or not 0 < z-a < 24*3600
            or not 0 < e-s < 24*3600 or greatest is not None and z <= greatest
            or (a,z) in seen or min(e,z) <= max(a,s)):
            raise ValueError("unordered, duplicated or invalid frozen pairing")
        greatest=z
        seen.add((a,z))
        if row["partition"]=="heldout":
            part="heldout"
        elif row["partition"]!=part:
            raise ValueError("nonchronological split")
        for k in REF_KEYS:
            n=row["ref"][k]
            if type(n) not in (float,int) or not isfinite(n) or not 0 <= n <= 1440:
                raise ValueError("invalid reference stage or duration value")
    if len({row["partition"] for row in cohort}) != 2:
        raise ValueError("development and holdout are both required")
    return cohort


def observation(unix,raw):
    x=json.loads(raw)
    h=x["header"]
    if int(h["unix"])!=unix:
        raise ValueError("archive index/header mismatch")
    gravity=tuple(x.get(k) for k in ("gravityXG","gravityYG","gravityZG"))
    sample=V18Sample(
        RecordHeader(h["version"],h["flags"],h["recordIndex"],h["unix"],h["subsecQ15"]),
        x["heartRate"],x.get("rrIntervalsMS",[]),x.get("rrPaddingValid",True),
        x.get("dynamicAccelG"),gravity if all(g is not None for g in gravity) else None,
        sleep_state=x.get("sleepState"),sleep_state_byte=x.get("sleepStateByte"),
        cardiac_flags=x.get("cardiacFlags"),hr_quality_flags=x.get("hrQualityFlags"),
        signal_quality_log_variance=x.get("signalQualityLogVariance"),heart_rate_alt=x.get("heartRateAlt"))
    # Require real valid intervals; no correlated feature fabricated from HR.
    rr=sample.rr_padding_valid and any(type(v) is int and 300<=v<=2000 for v in sample.rr_intervals_ms)
    return sample,WakeRow(unix,sample.heart_rate,sample.dynamic_accel_g,rr,
                          sample.sleep_state,sample.wearing)


def errors(row,end,stages):
    ref=row["ref"]
    return dict(onset=abs(row["a"]-row["s"])/60, end=abs(row["z"]-end)/60,
       tib=abs((end-row["s"])/60-ref["tib"]),total_sleep=abs(stages.asleep_min-ref["total_sleep"]),
       awake=abs(stages.wake_min-ref["awake"]),light=abs(stages.light_min-ref["light"]),
       deep=abs(stages.deep_min-ref["deep"]),rem=abs(stages.rem_min-ref["rem"]),
       restorative=abs(stages.restorative_min-ref["deep"]-ref["rem"]))


def evaluate(db, cohort):
    sums=defaultdict(list)
    reasons=defaultdict(Counter)
    changes=defaultdict(Counter)
    quality=defaultdict(Counter)
    transitions=defaultdict(Counter)
    for row in cohort:
        part=row["partition"]
        start,end=row["s"],row["e"]
        loaded=[observation(t,p) for t,p in db.execute(
            "select unix,payload from history_sample where unix>=? and unix<? order by unix",
            (start-4*3600,end+4*3600))]
        samples=[s for s,_ in loaded]
        features=[r for _,r in loaded if start<=r.unix<end+18*60]
        for x,y in zip(features, features[1:]):
            if y.unix==x.unix+1 and (x.band_state,y.band_state) in {(2,3),(3,2)}:
                transitions[part]["state_%s_to_%s" % (x.band_state,y.band_state)]+=1
        base=stage_sleep(samples,SleepPeriod(start,end-1,0,None))
        if not base.segments:
            raise ValueError("a frozen baseline no longer stages; rerun eligibility audit, do not drop it")
        base_error=errors(row,end,base)
        sums[part,"baseline"].append(base_error)
        support=stage_support(features,[(s.start_unix,s.end_unix,s.stage) for s in base.segments])
        for label,counts in support["stage_evidence"].items():
            for name,val in counts.items():
                quality[part,label][name]+=val
        for variant, explore in (("strict",False),("quiet_up",True)):
            r=evaluate_end(features,start,end,allow_quiet_up=explore)
            reasons[part,variant][r.reason]+=1
            if r.end_exclusive!=end:
                result=stage_sleep(samples,SleepPeriod(start,r.end_exclusive-1,0,None))
                if not result.segments:
                    raise ValueError("candidate became unstaged; report instead of selecting a new cohort")
                error=errors(row,r.end_exclusive,result)
                changes[part,variant]["changed"]+=1
                changes[part,variant]["worse_wake"]+=int(error["end"]>base_error["end"])
            else:
                error=base_error
            sums[part,variant].append(error)
    out={}
    for part in ("development","heldout"):
        base=sums[part,"baseline"]
        out[part]={"nights":len(base),"transitions":dict(transitions[part]),"stage_support":
                   {k:dict(quality[part,k]) for k in ("wake","light","deep","rem")}}
        for variant in ("baseline","strict","quiet_up"):
            arm=sums[part,variant]
            out[part][variant]={"mae_minutes":{key:round(mean(x[key] for x in arm),4)
                                              for key in arm[0]},
                                "decisions":dict(reasons[part,variant]),
                                "changed":changes[part,variant]["changed"],
                                "worse_wake":changes[part,variant]["worse_wake"]}
    return out


def stage_sensitivity(db, cohort):
    """Existing V4 preset versus legacy Python on the same fixed windows."""
    opts = SleepStageShadowOptions.candidate_v4_quality_gated()
    arms = defaultdict(list)
    for row in cohort:
        start, end = row["s"], row["e"]
        samples = [observation(t, p)[0] for t,p in db.execute(
            "select unix,payload from history_sample where unix>=? and unix<? order by unix",
            (start,end))]
        window = SleepPeriod(start,end-1,0,None)
        legacy = stage_sleep(samples,window)
        shadow = stage_sleep_shadow(samples,window,opts)
        if not legacy.segments or not shadow.segments:
            raise ValueError("staging variant cannot score the frozen window")
        for model,staged in (("legacy",legacy),("existing_v4_quality_gated",shadow)):
            arms[row["partition"],model].append(errors(row,end,staged))
    return {
        part: {model: {k:round(mean(row[k] for row in arms[part,model]),4)
                       for k in arms[part,model][0]}
               for model in ("legacy","existing_v4_quality_gated")}
        for part in ("development","heldout")
    }



def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--sqlite",type=Path,required=True)
    p.add_argument("--frozen-pairs",type=Path,required=True)
    p.add_argument("--pair-sha256",required=True)
    p.add_argument("--candidate-sha256",required=True)
    p.add_argument('--stage-sensitivity',action='store_true')
    args=p.parse_args()
    raw=args.frozen_pairs.read_bytes()
    source=Path(__file__).resolve().parents[1]/"whoop"/"sleep_wake_shadow.py"
    if sha256(raw).hexdigest()!=args.pair_sha256 or sha256(source.read_bytes()).hexdigest()!=args.candidate_sha256:
        p.error("split or shadow policy changed; do not compare")
    if args.sqlite.with_name(args.sqlite.name+"-wal").exists():
        p.error("require a closed SQLite export without an adjacent WAL")
    db=sqlite3.connect(args.sqlite.resolve().as_uri()+"?mode=ro&immutable=1",uri=True)
    try:
        result=(stage_sensitivity if args.stage_sensitivity else evaluate)(db,inputs(raw))
    finally:
        db.close()
    print(json.dumps({"status":"research_only","epoch_accuracy":None,"partitioned":result},
                     indent=2,allow_nan=False))


if __name__=="__main__":
    main()
