#!/usr/bin/env python3
"""Development-only fixed-window sleep shadow ablation. No production hooks.

Personal per-night outputs belong outside the repository. Cohort inputs and
arm definitions are pinned, previously scored holdout rows are never scored.
"""
from __future__ import annotations

import argparse
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
from dataclasses import replace
from hashlib import sha256
import json
from math import isfinite
from pathlib import Path
import sqlite3
from statistics import mean, median
import sys

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from tools.replay_sleep_wake_shadow import errors, inputs, observation
from whoop.health import SleepPeriod
from whoop.sleep_stage import SleepStageShadowOptions, stage_sleep, stage_sleep_shadow


def presets():
    v4=SleepStageShadowOptions.candidate_v4_quality_gated()
    # Drop one component at a time; the quality-gated numerical safeguards
    # remain untouched outside that arm. No hyperparameter search.
    return {
        "legacy": None,
        "v4": v4,
        "no_quiet_wake": replace(v4,quiet_wake_corroborated_v4=False),
        "no_state3_override": replace(v4,state3_wake_override=False),
        "no_autonomic_ratio": replace(v4,autonomic_ratio_weight=0.0),
        "no_missing_flatness_neutral": replace(v4,missing_flatness_neutral=False),
        "no_strict_rr_continuity": replace(v4,strict_rr_continuity=False),
    }


def development_only(rows):
    return [row for row in rows if row["partition"]=="development"]


def transition_summary(segments):
    previous=None
    contiguous_count=wake_light=0
    for part in segments:
        if previous and previous.end_unix==part.start_unix and previous.stage!=part.stage:
            contiguous_count+=1
            wake_light+=int({previous.stage,part.stage}=={"wake","light"})
        previous=part
    return {"contiguous_changes":contiguous_count,"wake_light_edges":wake_light}


def sustained_activity_candidate(rows, onset, end):
    """Retrospective change-point sensitivity; does not use firmware states.

    Personalized baseline is within-night median and MAD on qualifying quiet
    beats, not trained across nights. Require 4 of 5 dense minute blocks with
    HR + motion support, then reject later sustained quiet. A failure to
    observe does not establish sleep or wake. Returns detector end unchanged
    when evidence is insufficient. This is not an app algorithm.
    """
    if end-onset < 15*60:
        return end,"short_baseline"
    relevant=[r for r in rows if end-15*60<=r.unix<end+25*60]
    if len({r.unix for r in relevant})!=len(relevant):
        return end,"duplicate"
    valid={r.unix:r for r in relevant if r.worn and r.hr is not None and 35<=r.hr<=220
           and r.motion is not None and isfinite(r.motion) and r.motion>=0}
    baseline=[r.hr for unix,r in valid.items()
              if end-15*60<=unix<end-5*60 and r.motion<=.015 and r.rr_present]
    if len(baseline)<300:
        return end,"insufficient_baseline"
    center=median(baseline)
    rise=max(8,3*median(abs(x-center) for x in baseline))
    marks=[]
    for minute in range(end-180,end+25*60,60):
        block=[valid[t] for t in range(minute,minute+60) if t in valid]
        if len(block)<54 or max((b-a for a,b in zip(
              [minute-1]+[r.unix for r in block],[r.unix for r in block]+[minute+60])),default=99)>9:
            kind="missing"
        else:
            hr=median(r.hr for r in block)
            if hr>=center+rise and sum(r.motion>=.03 for r in block)>=15:
                kind="active"
            elif hr<=center+3 and sum(r.motion<=.015 for r in block)>=45:
                kind="quiet"
            else:
                kind="ambiguous"
        marks.append(kind)
    for i in range(len(marks)-4):
        block=marks[i:i+5]
        if block[0]!="active" or block.count("active")<4 or "missing" in block:
            continue
        tail=marks[i+5:]
        if len(tail)<3 or tail.count("missing")>1:
            continue
        if any(tail[j:j+3]==["quiet"]*3 for j in range(len(tail)-2)):
            continue
        return end-180+60*i,"confirmed_activity_counterfactual"
    return end,"no_durable_change_point"


def evaluate_night(task):
    path,row,ordinal=task
    start,end=row["s"],row["e"]
    conn=sqlite3.connect(path+"?mode=ro&immutable=1",uri=True)
    try:
        subset=[observation(t,p) for t,p in conn.execute(
            "select unix,payload from history_sample where unix>=? and unix<? order by unix",
            (max(start,end-15*60),end+25*60))]
        samples=[observation(t,p)[0] for t,p in conn.execute(
            "select unix,payload from history_sample where unix>=? and unix<? order by unix",(start,end))]
    finally:
        conn.close()
    win=SleepPeriod(start,end-1,0,None)
    arms={}
    for key,opts in presets().items():
        result=stage_sleep(samples,win) if opts is None else stage_sleep_shadow(samples,win,opts)
        if not result.segments:
            raise ValueError("frozen development night not stageable for arm "+key)
        mae=errors(row,end,result)
        signed_awake=result.wake_min-row["ref"]["awake"]
        arms[key]={"error_minutes":mae,"awake_signed_minutes":signed_awake,
                   **transition_summary(result.segments)}
    changed,reason=sustained_activity_candidate([r for _,r in subset],start,end)
    return {
        "development_ordinal":ordinal,
        "arms":arms,
        "activity_sensitivity":{"reason":reason,"shift_seconds":changed-end,
           "end_error_before_minutes":abs(end-row["z"])/60,
           "end_error_after_minutes":abs(changed-row["z"])/60},
    }


def summarize(rows):
    result={}
    for arm in presets():
        metrics=list(rows[0]["arms"][arm]["error_minutes"])
        items=[r["arms"][arm] for r in rows]
        worst=max(rows,key=lambda r:r["arms"][arm]["error_minutes"]["awake"])
        result[arm]={
            "mae_minutes":{k:round(mean(x["error_minutes"][k] for x in items),4) for k in metrics},
            "mean_awake_signed_minutes":round(mean(x["awake_signed_minutes"] for x in items),4),
            "maximum_awake_error_minutes":round(worst["arms"][arm]["error_minutes"]["awake"],4),
            "maximum_awake_error_ordinal":worst["development_ordinal"],
            "mean_wake_light_edges":round(mean(x["wake_light_edges"] for x in items),4),
        }
    wake=[r["activity_sensitivity"] for r in rows]
    return {"stage_arms":result,"activity_sensitivity":{
        "reasons":dict(Counter(w["reason"] for w in wake)),
        "changed":sum(w["shift_seconds"]!=0 for w in wake),
        "worse":sum(w["end_error_after_minutes"]>w["end_error_before_minutes"] for w in wake),
        "end_mae_before_minutes":round(mean(w["end_error_before_minutes"] for w in wake),4),
        "end_mae_after_minutes":round(mean(w["end_error_after_minutes"] for w in wake),4),
    }}


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--sqlite",type=Path,required=True)
    p.add_argument("--frozen-pairs",type=Path,required=True)
    p.add_argument("--pair-sha256",required=True)
    p.add_argument("--local-report",type=Path,required=True)
    p.add_argument("--jobs",type=int,choices=(1,2,3),default=1)
    args=p.parse_args()
    raw=args.frozen_pairs.read_bytes()
    if sha256(raw).hexdigest()!=args.pair_sha256:
        p.error("cohort digest mismatch")
    root=Path(__file__).resolve().parents[1]
    if args.local_report.resolve().is_relative_to(root):
        p.error("personal report must be outside source control")
    database=args.sqlite.resolve()
    if database.with_name(database.name+"-wal").exists():
        p.error("require a closed export without a WAL")
    all_rows=inputs(raw)
    dev=development_only(all_rows)
    work=[(database.as_uri(),r,i) for i,r in enumerate(dev,1)]
    if args.jobs==1:
        reports=[evaluate_night(x) for x in work]
    else:
        with ProcessPoolExecutor(max_workers=args.jobs) as pool:
            reports=list(pool.map(evaluate_night,work))
    summary={"scope":"development_only","nights":len(dev),
             "previous_holdout_not_scored":len(all_rows)-len(dev),
             "clinical_accuracy":None,"epoch_accuracy":None,
             **summarize(reports)}
    with args.local_report.open("x",encoding="utf-8") as out:
        json.dump({**summary,"per_night":reports},out,indent=2,allow_nan=False)
    print(json.dumps(summary,indent=2,allow_nan=False))


if __name__=="__main__":
    main()
