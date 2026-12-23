#!/usr/bin/env python3
"""Generate identical deterministic raw inputs and compare actual native traces.

Requires root's source-exact Swift probe. Known mismatches are reported, not
masked, and never converted to a blanket parity claim. No private recordings.
"""
from __future__ import annotations
import argparse
import dataclasses
import hashlib
import json
import math
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT))
from whoop.records import RecordHeader, V18Sample
from whoop.health import SleepPeriod
from whoop import sleep_stage as st

BASE=1_800_000_000
OUT=Path(__file__).parent/'results'


def fixtures():
    def make(name, n=900, offset=0, transform=None):
        start=BASE+offset
        rows=[]
        for i in range(n):
            row={'unix':start+i, 'hr':60, 'rr':[], 'gravity':[0.,0.,1.], 'accel':0.0, 'state':2}
            if transform:
                row=transform(i,row)
            if row is not None: rows.append(row)
        return {'name':name,'start':start,'end':start+n,'samples':rows,'variant':'v1'}
    def change(**values): return lambda i,r:{**r,**{k:(v(i) if callable(v) else v) for k,v in values.items()}}
    cases=[
        make('constant_hr_gravity'),
        make('partial_boundaries',offset=7,n=907),
        make('missing_motion',transform=change(gravity=None,accel=None)),
        make('missing_hr_all',transform=change(hr=0)),
        make('hr_below_swift_floor',transform=change(hr=34)),
        make('hr_at_floor',transform=change(hr=35)),
        make('hr_above_swift_ceiling',transform=change(hr=221)),
        make('off_wrist',transform=change(skinTemp=20.,accel=0.)),
        make('hr_variable',n=3600,transform=change(hr=lambda i:60+round(3*math.sin(2*math.pi*i/373)))),
        make('hr_middle_gap',transform=lambda i,r:None if 300<=i<390 else r),
        make('sparse_hr',transform=lambda i,r:r if i%30==0 else None),
        make('gap_during_onset',transform=lambda i,r:None if 240<=i<270 else r),
        make('partial_motion',transform=change(gravity=lambda i:[0.,0.,1.] if i%2==0 else None,accel=None)),
        make('isolated_gravity_spike',transform=change(gravity=lambda i:[.1 if i==450 else 0.,0.,1.])),
        make('dynamic_accel_only',transform=change(accel=.3)),
        make('rr_one_per_second',transform=change(rr=lambda i:[round(1000+40*math.sin(2*math.pi*i*.27))])),
        make('rr_multiple_per_second',transform=change(hr=100,rr=lambda i:[round(600+30*math.sin(i*.7)),round(600+30*math.cos(i*.9))])),
        make('rr_packet_gaps',transform=change(rr=lambda i:[] if i%17==0 else [round(1000+40*math.sin(i*.27))])),
        make('rr_invalid',transform=change(rr=lambda i:[100,3000] if i%7==0 else [1000])),
        make('timestamp_discontinuity',transform=lambda i,r:None if 300<=i<600 else r),
    ]
    dup=make('duplicate_packets')
    dup['samples']+= [{**r,'hr':80,'rr':[750]} for r in dup['samples'][100:200]]
    cases.append(dup)
    return {'schema':1,'description':'Generated deterministic synthetic cases; end is exclusive; not physical/PSG data','cases':cases}


def _population_inputs(case):
    # The reference averages duplicate fields; this is deliberately not rewritten
    # as Swift whole-packet selection. Native comparison exposes that difference.
    hrs={};grav={};rr={}
    samples=[]
    for i,row in enumerate(case['samples']):
        s=V18Sample(RecordHeader(18,0,i,row['unix'],0),row['hr'],row.get('rr',[]),
                    gravity_g=tuple(row['gravity']) if row.get('gravity') else None,
                    dynamic_accel_g=row.get('accel'),sleep_state=row.get('state'),skin_temp_c=row.get('skinTemp'))
        samples.append(s)
        if not case['start']<=s.unix<case['end']: continue
        if s.heart_rate>0: hrs.setdefault(s.unix,[]).append(s.heart_rate)
        if s.gravity_g is not None: grav.setdefault(s.unix,[]).append(s.gravity_g)
        for v in s.rr_intervals_ms:
            if st.RR_MIN_MS<=v<=st.RR_MAX_MS: rr.setdefault(s.unix,[]).append(float(v))
    h={t:sum(v)/len(v) for t,v in hrs.items()}
    g={t:tuple(sum(x[j] for x in v)/len(v) for j in range(3)) for t,v in grav.items()}
    feats=st._features(case['start'],case['end'],h,g,rr)
    return samples,feats


def reference(case):
    samples,feats=_population_inputs(case)
    period=SleepPeriod(case['start'],case['end']-1,1.,60.)
    result=st.stage_sleep(samples,period)
    population=[f for f in feats if f.hr is not None]
    groups=[]
    for i,f in enumerate(feats):
        if f.hr is None: continue
        if not groups or i!=groups[-1][-1]+1: groups.append([])
        groups[-1].append(i)
    groups=[[feats[i] for i in group] for group in groups]
    bases=[st._base_emissions(g,population) for g in groups]
    provisional=[st._viterbi(e) for e in bases]
    origin=None
    if groups:
        onset=st._sustained_sleep_onset(provisional[0])
        if len(groups)==1: origin=groups[0][onset if onset is not None else 0].minutes
        elif onset is not None and onset>0 and 'awake' in provisional[0][:onset]: origin=groups[0][onset].minutes
    trace=[]
    zvar=st._zfun([f.hr_var for f in population]); zmove=st._zfun([f.move_frac for f in population]); flat=sorted(f.hr_flat11 for f in population if f.hr_flat11 is not None)
    for group,em in zip(groups,bases):
        localhr=st._local_hr_zscores(group)
        guarded=[row.copy() for row in em]
        for i,f in enumerate(group):
            since=f.minutes-origin if origin is not None else math.inf
            guarded[i]['deep']-=st._deep_latency_guard(since); guarded[i]['rem']-=st._rem_latency_guard(since)
        seq=st._viterbi(guarded)
        final=st._labels_with_onset(group,em,origin)
        for i,f in enumerate(group):
            since=f.minutes-origin if origin is not None else math.inf
            trace.append({'startUnix':f.start,'endUnixExclusive':f.end,'hr':f.hr,'hrVar':f.hr_var,'hrFlat11':f.hr_flat11,
                'moveFrac':f.move_frac,'jerkMax':f.jerk_max,'respReg':f.resp_reg,'clock':f.clock,'localHRZ':localhr[i],
                'flatPercentile':st._percentile_rank(flat,f.hr_flat11) if f.hr_flat11 is not None else None,
                'deepGatePenalty':st.DEEP_GATE_SLOPE*max(0,st._percentile_rank(flat,f.hr_flat11)-st.DEEP_GATE_THRESHOLD),
                'zVar':zvar(f.hr_var),'zMove':zmove(f.move_frac),
                'deepEmission':guarded[i]['deep'],'remEmission':guarded[i]['rem'],'lightEmission':guarded[i]['light'],'wakeEmission':guarded[i]['awake'],
                'deepLatencyPenalty':st._deep_latency_guard(since),'remLatencyPenalty':st._rem_latency_guard(since),
                'localWinnerBeforeGuard':max(st.STAGE_NAMES,key=lambda s:em[i][s]).replace('awake','wake'),
                'localWinnerAfterGuard':max(st.STAGE_NAMES,key=lambda s:guarded[i][s]).replace('awake','wake'),
                'sequenceWinner':seq[i].replace('awake','wake'),'finalStage':final[i].replace('awake','wake')})
    if not result.segments: trace=[]
    return {'name':case['name'],'staging':{'deepMinutes':result.deep_min,'lightMinutes':result.light_min,'remMinutes':result.rem_min,
        'wakeMinutes':result.wake_min,'epochs':result.epochs,'hrCoverage':result.hr_coverage,
        'segments':[{'startUnix':s.start_unix,'endUnix':s.end_unix,'stage':s.stage} for s in result.segments]},'trace':trace}


def close(a,b):
    if isinstance(a,(int,float)) and isinstance(b,(int,float)):
        return math.isclose(a,b,rel_tol=1e-6,abs_tol=1e-8)
    return a==b


def compare(data,native):
    if isinstance(native,dict): native=native.get('cases',native.get('results',[]))
    native={r['name']:r for r in native}
    out=[]
    for case in data['cases']:
        py=reference(case); sw=native.get(case['name'])
        if sw is None:
            out.append({'name':case['name'],'error':'missing native case'}); continue
        ps,ss=py['staging'],sw['staging']
        pt={r['startUnix']:r for r in py['trace']}; srt={r['startUnix']:r for r in sw['trace']}
        common=sorted(set(pt)&set(srt)); allkeys=set().union(*(r.keys() for r in pt.values())) if pt else set()
        fields={}
        examples=[]
        for key in sorted(allkeys-{'startUnix'}):
            same=sum(close(pt[t].get(key),srt[t].get(key)) for t in common)
            deltas=[abs(pt[t][key]-srt[t][key]) for t in common if isinstance(pt[t].get(key),(int,float)) and isinstance(srt[t].get(key),(int,float))]
            fields[key]={'matched':same,'compared':len(common),'max_abs_difference':max(deltas) if deltas else None}
            if same<len(common):
                t=next(t for t in common if not close(pt[t].get(key),srt[t].get(key)))
                examples.append({'field':key,'epoch_start':t,'python':pt[t].get(key),'swift':srt[t].get(key)})
        summary={k:{'python':v,'swift':ss.get(k),'matches':close(v,ss.get(k))} for k,v in ps.items() if k!='segments'}
        out.append({'name':case['name'],'python_trace_count':len(pt),'swift_trace_count':len(srt),'common_epochs':len(common),
            'python_only_epoch_count':len(pt.keys()-srt.keys()),'swift_only_epoch_count':len(srt.keys()-pt.keys()),
            'summary':summary,'segments_match':ps['segments']==ss['segments'],'fields':fields,'first_mismatch_by_field':examples,
            'all_common_fields_match':bool(common) and all(f['matched']==f['compared'] for f in fields.values())})
    return {'evidence':'Direct native Swift versus Python on identical generated input cases; see unresolved differences. Not PSG validation.',
        'numeric_tolerance':{'absolute':1e-8,'relative':1e-6},'native_output_sha256':hashlib.sha256(json.dumps(native,sort_keys=True).encode()).hexdigest(),
        'cases':out}


def main():
    ap=argparse.ArgumentParser();ap.add_argument('--write-input',type=Path);ap.add_argument('--swift-output',type=Path);ap.add_argument('--output',type=Path,default=OUT/'native_parity.json')
    args=ap.parse_args();data=fixtures()
    if args.write_input:
        args.write_input.parent.mkdir(parents=True,exist_ok=True);args.write_input.write_text(json.dumps(data,separators=(',',':'))+'\n')
        print(f'{len(data["cases"])} cases written: {args.write_input}')
    if args.swift_output:
        result=compare(data,json.loads(args.swift_output.read_text()));args.output.parent.mkdir(parents=True,exist_ok=True);args.output.write_text(json.dumps(result,indent=2,allow_nan=False)+'\n')
        print('Compared',len(result['cases']),'cases; exact segment matches',sum(r.get('segments_match',False) for r in result['cases']))

if __name__=='__main__':main()
