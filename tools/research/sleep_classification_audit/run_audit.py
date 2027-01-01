#!/usr/bin/env python3
"""Deterministic mathematical experiments, NOT native Swift/physical/PSG results.

Only controlled signals are generated. Source coefficients are imported from
whoop.sleep_stage; explicit Swift RSA/run and packet-time replicas are below.
All timing-anchor assumptions and observational limits are written to outputs.
"""
from __future__ import annotations
import argparse
import contextlib
import csv
import dataclasses
import gzip
import json
import math
from pathlib import Path
import random
import statistics
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT))
from whoop import sleep_stage as st

OUT = Path(__file__).parent / 'results'
STAGES = st.STAGE_NAMES


def dump(name, value):
    OUT.mkdir(parents=True, exist_ok=True)
    data = (json.dumps(value, indent=2, allow_nan=False) + '\n').encode()
    if name in {'quiet_awake.json', 'hr_plateaus.json', 'rr_rsa.json'}:
        # Lossless complete traces, with stable gzip metadata for reproduction.
        (OUT / (name + '.gz')).write_bytes(gzip.compress(data, mtime=0))
    else:
        (OUT / name).write_bytes(data)


def winner(row):
    return max(STAGES, key=lambda s: row[s])  # same strict-order tie policy


def counts(labels, epoch_minutes=0.5):
    return {s: sum(x == s for x in labels) * epoch_minutes for s in STAGES}


def runs(labels):
    out = []
    for i, label in enumerate(labels):
        if out and out[-1]['stage'] == label:
            out[-1]['end_epoch_exclusive'] = i + 1
        else:
            out.append({'start_epoch': i, 'end_epoch_exclusive': i + 1, 'stage': label})
    return out


@contextlib.contextmanager
def model(transitions=None, priors=None):
    old_t, old_p = st.TRANSITION, st.BASE_LOG_PRIOR
    if transitions is not None:
        st.TRANSITION = transitions
    if priors is not None:
        st.BASE_LOG_PRIOR = priors
    try:
        yield
    finally:
        st.TRANSITION, st.BASE_LOG_PRIOR = old_t, old_p


def controlled_epochs(kinds):
    """Explicit feature-level intervention, never claimed to be physical data.

    strong Wake uses measured motion/HR variability; quiet uses zero observed
    motion; sleep is simply the named low-motion input, not a ground truth label.
    """
    out = []
    for i, k in enumerate(kinds):
        active = k == 'strong_wake'
        hr = 80.0 if active or k == 'quiet_high_hr' else 55.0
        out.append(st._Epoch(start=i * 30, end=(i + 1) * 30, hr=hr,
            hr_var=5.0 if active else (3.0 if k == 'quiet_high_hr' else 1.0),
            hr_flat11=2.0, move_frac=(0.8 if active else None if k == 'missing_motion' else 0.0),
            jerk_max=0.1 if active else 0.0, resp_reg=None,
            clock=(i + 0.5) / max(1, len(kinds)), jerk_scale=0.001, minutes=(i + 0.5) * 0.5))
    return out


def analyze_features(feats):
    em = st._base_emissions(feats)
    provisional = st._viterbi(em)
    onset = st._sustained_sleep_onset(provisional)
    origin = feats[onset].minutes if onset is not None else feats[0].minutes
    guarded = [dict(row) for row in em]
    for f, row in zip(feats, guarded):
        row['deep'] -= st._deep_latency_guard(f.minutes - origin)
        row['rem'] -= st._rem_latency_guard(f.minutes - origin)
    seq = st._viterbi(guarded)
    final = ['awake' if f.minutes < origin else s for f, s in zip(feats, seq)]
    return {'emissions_before_guard': em, 'emissions_after_guard': guarded,
            'local_before': [winner(e) for e in em], 'local_after': [winner(e) for e in guarded],
            'provisional': provisional, 'sequence': seq, 'final': final,
            'onset_epoch': onset, 'onset_minutes': origin}


def quiet_awake():
    results = []
    for n in [1, 2, 3, 5, 10, 20, 60]:
        scenarios = {
            'strong_wake_terminal_quiet': ['strong_wake'] * 10 + ['quiet'] * n,
            'sleep_strong_wake_terminal_quiet': ['sleep'] * 30 + ['strong_wake'] * 10 + ['quiet_high_hr'] * n,
            'strong_wake_quiet_sleep_resumption': ['strong_wake'] * 10 + ['quiet'] * n + ['sleep'] * 60,
            'strong_wake_quiet_strong_wake': ['strong_wake'] * 10 + ['quiet'] * n + ['strong_wake'] * 10,
            'sleep_isolated_quiet_wake_sleep': ['sleep'] * 60 + ['quiet_high_hr'] * n + ['sleep'] * 60,
            'bathroom_return_motionless_wake': ['sleep'] * 60 + ['strong_wake'] * 10 + ['quiet_high_hr'] * n + ['sleep'] * 60,
            'quiet_wake_before_sleep': ['quiet_high_hr'] * n + ['sleep'] * 60,
        }
        for name, kinds in scenarios.items():
            feats = controlled_epochs(kinds)
            a = analyze_features(feats)
            first_quiet = next(i for i, k in enumerate(kinds) if k.startswith('quiet'))
            last_quiet = first_quiet + n
            trace = [{**dataclasses.asdict(f), 'input_kind': k,
                      'emission_before': a['emissions_before_guard'][i],
                      'emission_after': a['emissions_after_guard'][i],
                      'local_winner': a['local_after'][i], 'provisional': a['provisional'][i],
                      'sequence_winner': a['sequence'][i], 'final_reference_label': a['final'][i]}
                     for i, (f, k) in enumerate(zip(feats, kinds))]
            changed = next((i for i in range(first_quiet, len(kinds))
                            if a['final'][i] == 'light'), None)
            results.append({'scenario': name, 'quiet_epochs': n, 'quiet_range': [first_quiet, last_quiet],
                            'first_light_epoch_at_or_after_quiet': changed,
                            'onset_epoch': a['onset_epoch'], 'trace': trace})
    for name, kinds in [('entire_motionless_night', ['quiet'] * 960),
                        ('missing_motion_night', ['missing_motion'] * 180)]:
        a = analyze_features(controlled_epochs(kinds))
        results.append({'scenario': name, 'epochs': len(kinds),
                        'local_labels': runs(a['local_after']), 'sequence_labels': runs(a['sequence']),
                        'final_labels': runs(a['final']), 'duration_minutes': counts(a['final'])})
    # Analytic counterexample isolates sequence persistence from population changes.
    # A quiet emission has strictly lower Wake than Light, yet terminal persistence
    # can win globally. Only hypothetical transitions are changed, never source.
    counterexamples = []
    for stay in [0.75, 0.85, 0.90, 0.95, 0.99]:
        matrix = {s: dict(row) for s, row in st.TRANSITION.items()}
        matrix['awake']['awake'], matrix['awake']['light'] = stay, 1-stay
        for n in [1, 2, 3, 5, 10]:
            quiet = {'deep': -20.0, 'rem': -20.0, 'light': math.log(0.5), 'awake': math.log(0.1)}
            strong = {'deep': -20.0, 'rem': -20.0, 'light': -20.0, 'awake': 6.0}
            for suffix in ['terminal', 'strong_wake', 'sleep']:
                rows = [strong] * 10 + [quiet] * n
                if suffix == 'strong_wake': rows += [strong] * 10
                if suffix == 'sleep': rows += [{'deep': -20.0, 'rem': -20.0, 'light': 0., 'awake': -20.}] * 10
                with model(transitions=matrix): path = st._viterbi(rows)
                counterexamples.append({'wake_stay': stay, 'quiet_epochs': n, 'suffix': suffix,
                    'quiet_local_winner': winner(quiet), 'path': path,
                    'first_light_epoch_at_or_after_quiet': next((i for i in range(10, len(path)) if path[i]=='light'),None)})
    dump('quiet_awake.json', {'evidence': 'reproducible synthetic mathematical behavior; not PSG',
        'limitations': 'Feature-level reference decoder; final labels include pre-onset forcing but not Swift firmware-state override. Native harness covers published labels separately.',
        'feature_scenarios': results, 'transition_counterexample_search': counterexamples})


def hr_plateaus():
    rows = []
    seconds = 4 * 3600
    onset = 90 * 60
    for base in [40.0, 55.0, 80.0]:
        for variability in [0.0, 0.5, 3.0]:
            for missing in ['none', 'central_30s_gap', 'central_20min_gap']:
                for duration in [5, 10, 15, 20, 30, 45, 60, 90]:
                    offset = onset + duration * 60
                    center = (onset + offset) // 2
                    gap = 0 if missing == 'none' else 15 if missing=='central_30s_gap' else 600
                    sec0 = {s: base + variability * (math.sin(2*math.pi*s/37) + 0.5*math.sin(2*math.pi*s/113))
                            for s in range(seconds) if not gap or not center-gap <= s < center+gap}
                    for delta in [4.0, 8.0, 12.0]:
                        sec1 = {s: h+(delta if onset <= s < offset else 0) for s,h in sec0.items()}
                        # HR moments and actual clipped 30s coverage are extracted;
                        # gravity intentionally constant, RR deliberately absent.
                        gravity = {s:(0.0,0.0,1.0) for s in sec0}
                        f0 = st._features(0, seconds, sec0, gravity, {})
                        f1 = st._features(0, seconds, sec1, gravity, {})
                        # Run-local HR scores matching the gap-reset control flow.
                        groups = []; group=[]
                        for i,f in enumerate(f1):
                            if f.hr is None:
                                if group: groups.append(group); group=[]
                            else: group.append(i)
                        if group: groups.append(group)
                        population0 = [f for f in f0 if f.hr is not None]
                        population1 = [f for f in f1 if f.hr is not None]
                        local={}; differences={}
                        for group in groups:
                            g0=[f0[i] for i in group]; g1=[f1[i] for i in group]
                            z=st._local_hr_zscores(g1)
                            e0=st._base_emissions(g0,population0); e1=st._base_emissions(g1,population1)
                            for i,zv,a,b in zip(group,z,e0,e1):
                                local[i]=zv; differences[i]={s:b[s]-a[s] for s in STAGES}
                        inside=[i for i,f in enumerate(f1) if onset<=f.start<offset and i in local]
                        near=sorted(inside,key=lambda i:abs(f1[i].start-center))[:2]
                        labels0=st._labels_for_valid_runs(f0); labels1=st._labels_for_valid_runs(f1)
                        rows.append({'baseline_bpm':base,'variability_amplitude_bpm':variability,'increase_bpm':delta,
                            'plateau_minutes':duration,'missing':missing,'valid_plateau_epochs':len(inside),
                            'mean_local_z':statistics.mean(local[i] for i in inside) if inside else None,
                            'minimum_local_z':min((local[i] for i in inside),default=None),
                            'zero_z_fraction':sum(abs(local[i])<1e-9 for i in inside)/len(inside) if inside else None,
                            'center_nearest_valid_z':[local[i] for i in near],
                            'mean_emission_delta':{s:statistics.mean(differences[i][s] for i in inside) if inside else None for s in STAGES},
                            'center_emission_delta':[differences[i] for i in near],
                            'reference_duration_delta_minutes':{s:counts(labels1)[s]-counts(labels0)[s] for s in STAGES},
                            'changed_reference_epochs':sum(a!=b for a,b in zip(labels0,labels1))})
    dump('hr_plateaus.json', {'evidence':'source-equation synthetic experiment; normalization is not staging error',
        'parameters':{'window_seconds':seconds,'plateau_start_seconds':onset,'hr_signal':'baseline + A*(sin(2pi*t/37)+0.5sin(2pi*t/113)) + plateau; deterministic continuous BPM',
                      'motion':'constant measured gravity', 'rr':'absent', 'missing_hr_policy':'split valid runs, population moments across valid epochs'},
        'rows':rows})


def prior_analysis():
    import numpy as np
    matrix=np.array([[st.TRANSITION[a][b] for b in STAGES] for a in STAGES])
    a=matrix.T-np.eye(4); a[-1]=1; b=np.array([0.,0.,0.,1.])
    pi=np.linalg.solve(a,b)
    raw=np.array([math.exp(st.BASE_LOG_PRIOR[s]) for s in STAGES]); prior=raw/raw.sum()
    cases={'quiet':controlled_epochs(['quiet']*240),
           'bathroom':controlled_epochs(['sleep']*120+['strong_wake']*10+['quiet_high_hr']*20+['sleep']*90),
           'variable_hr':controlled_epochs(['quiet_high_hr' if (i//20)%2 else 'sleep' for i in range(240)])}
    out=[]
    for name,feats in cases.items():
        for strategy, values in [('retained',st.BASE_LOG_PRIOR.copy()),('removed',{s:0. for s in STAGES}),
                                  ('stationary_potential',{s:math.log(float(pi[i])) for i,s in enumerate(STAGES)})]:
            with model(priors=values): result=analyze_features(feats)
            out.append({'scenario':name,'prior_strategy':strategy,'durations_minutes':counts(result['final']),
                        'sequence':runs(result['sequence']),'final':runs(result['final'])})
    dump('transition_priors.json',{'stage_order':STAGES,'transition':matrix.tolist(),
        'row_sums':matrix.sum(axis=1).tolist(),'stationary':dict(zip(STAGES,pi.tolist())),
        'raw_emission_prior':dict(zip(STAGES,raw.tolist())), 'normalized_emission_prior':dict(zip(STAGES,prior.tolist())),
        'stationary_residual':float(np.max(np.abs(pi@matrix-pi))),
        'interpretation':'Handcrafted emissions are unnormalized potentials, not established conditional likelihoods. Adding a stationary potential is an analytic sensitivity case, not empirical recalibration or recommended change.',
        'comparisons':out})


def motion():
    rows=[]
    for resolution in [0.,1e-6,1e-5,1e-4,0.001,0.002,0.005,0.01,0.05]:
        for amplitude in [0.,0.0005,0.005,0.05]:
            for missing in ['none','every_other_second','middle_epoch','last_7_seconds']:
                n=607
                hr={s:60. for s in range(n)}
                g={}
                for s in range(n):
                    if ((missing=='every_other_second' and s%2) or
                        (missing=='middle_epoch' and 270<=s<300) or
                        (missing=='last_7_seconds' and s>=600)): continue
                    v=amplitude*math.sin(2*math.pi*s/97)
                    if resolution: v=round(v/resolution)*resolution
                    g[s]=(v,0.,1.)
                feats=st._features(0,n,hr,g,{})
                a=analyze_features(feats)
                rows.append({'resolution_g':resolution,'amplitude_g':amplitude,'missing':missing,
                    'jerk_scale':feats[0].jerk_scale,'mean_move_fraction':statistics.mean(f.move_frac for f in feats if f.move_frac is not None) if any(f.move_frac is not None for f in feats) else None,
                    'quiescent_epochs':sum(st._motion_quiescent(f) for f in feats),
                    'unobserved_motion_epochs':sum(f.move_frac is None for f in feats),
                    'wake_local_epochs':a['local_after'].count('awake'),'wake_sequence_epochs':a['sequence'].count('awake'),
                    'wake_final_epochs':a['final'].count('awake'),'partial_last_epoch_seconds':feats[-1].end-feats[-1].start})
    spikes=[]
    for spike in [0.00001,0.0001,0.001,0.1]:
        g={s:((spike if s==300 else 0.),0.,1.) for s in range(1800)}
        feats=st._features(0,1800,{s:60. for s in g},g,{})
        a=analyze_features(feats)
        spikes.append({'spike_g':spike,'local':runs(a['local_after']),'sequence':runs(a['sequence']),'final':runs(a['final'])})
    dump('motion_quantization.json',{'evidence':'hardware-dependent hypothesis illustrated synthetically; no physical noise floor inferred',
        'rows':rows,'isolated_spikes':spikes})


def swift_rsa_replica(beats):
    """Finite/chronological run split and fallback as Swift V1; not native execution."""
    groups=[]
    for t,rr in beats:
        if not(math.isfinite(t) and math.isfinite(rr)): continue
        if groups and t>groups[-1][-1][0] and math.floor(t)-math.floor(groups[-1][-1][0])<=1:
            groups[-1].append((t,rr))
        else: groups.append([(t,rr)])
    for g in sorted(groups,key=lambda x:-len(x)):
        # st helper re-sorts equal times, but these groups strictly increase.
        value=st._resp_regularity(g)
        if value is not None: return value,len(g),g[-1][0]-g[0][0]
    return None,0,0


def rr_and_rsa():
    loss=[]
    for hr in range(35,221):
        for noise in [0.,0.01]:
            rng=random.Random(515000+hr)
            t=0.37; true=[]
            while t<600:
                rr=60000/hr*(1+rng.gauss(0,noise))
                t+=rr/1000
                if t<600: true.append((t,rr))
            # Assumed one packet per measured second carrying beats in that second.
            packets={s:[] for s in range(600)}
            for t,rr in true: packets[math.floor(t)].append(rr)
            timeline=[(s+i/len(v),rr) for s,v in packets.items() for i,rr in enumerate(v)]
            valid=[(t,rr) for t,rr in timeline if st.RR_MIN_MS<=rr<=st.RR_MAX_MS]
            accepted=sum(b[0]>a[0] and math.floor(b[0])-math.floor(a[0])<=1 for a,b in zip(valid,valid[1:]))
            possible=max(0,len(valid)-1)
            loss.append({'hr_bpm':hr,'noise_fraction':noise,'raw_beats':len(timeline),'in_range_beats':len(valid),
                         'measured_empty_seconds':sum(not v for v in packets.values()),'potential_adjacent_pairs':possible,
                         'retained_pairs':accepted,'pair_loss_fraction':1-accepted/possible if possible else None,
                         'nn_coverage_before_artifact_screen':min(1.,len(valid)/(600*hr/60))})
    rsa=[]
    for hr in [40,50,60,90,120]:
        for duration in [20,30,60,120,210]:
            for modulation in [0.,0.02,0.08]:
                for missing in ['none','periodic_packet_gap','reversed_once']:
                    rng=random.Random(515)
                    t=.37; true=[]
                    while t<duration:
                        rr=60000/hr*(1+modulation*math.sin(2*math.pi*.25*t)+rng.gauss(0,.005))
                        t+=rr/1000
                        if t<duration: true.append((t,rr))
                    packets={}
                    for t,rr in true:
                        second=math.floor(t)
                        if missing=='periodic_packet_gap' and second%17==0: continue
                        packets.setdefault(second,[]).append(rr)
                    synthetic=[(s+i/len(v),rr) for s,v in sorted(packets.items()) for i,rr in enumerate(v)]
                    if missing=='reversed_once' and len(synthetic)>4: synthetic[3],synthetic[4]=synthetic[4],synthetic[3]
                    reg,n,span=swift_rsa_replica(synthetic)
                    actual,nt,spant=swift_rsa_replica(true)
                    rsa.append({'hr_bpm':hr,'duration_s':duration,'respiratory_modulation_fraction':modulation,
                        'respiratory_hz':.25,'beat_noise_fraction':.005,'missing':missing,
                        'synthetic_packet_time_regularity':reg,'selected_beats':n,'selected_span_s':span,
                        'known_true_time_regularity_same_rule':actual,'true_time_selected_beats':nt,'true_time_span_s':spant})
    dump('rr_rsa.json',{'evidence':'reproducible synthetic behavior under explicit unverified packet model',
        'timing_assumption':'Packet second s contains RR values of beats physically occurring in [s,s+1), original temporal order, no transport delay; beat time synthetic s+i/n. This assumption is not established for WHOOP hardware.',
        'limitations':'Pair counts shown before local-median artifact filtering; low-noise model. Empty measured seconds do not prove continuity in device captures. True-time comparison has privileged generative times. No Lomb-Scargle improvement claim. Modulation absent still has white noise; high concentration is not a measured breathing rate.',
        'pair_loss':loss,'respiratory_regularity':rsa})


def main():
    parser=argparse.ArgumentParser(); parser.add_argument('--only',choices=['quiet','hr','priors','motion','rr'])
    args=parser.parse_args()
    todo={'quiet':quiet_awake,'hr':hr_plateaus,'priors':prior_analysis,'motion':motion,'rr':rr_and_rsa}
    for name,fn in todo.items():
        if args.only is None or args.only==name:
            fn(); print('wrote',name,flush=True)


if __name__=='__main__': main()
