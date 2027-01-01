"""Offline annotated-set baseline for the public three-exercise RecoFit CSV subset."""
import argparse
import csv
import json
import math
from pathlib import Path


def mean(a):
    a = list(a)
    return sum(a) / len(a)


def quantile(a, f):
    return sorted(a)[math.ceil(len(a) * f) - 1]


def describe(rows):
    cols = [[mean(r[k] for r in rows[i:i+5]) for i in range(0, len(rows)-4, 5)]
            for k in range(6)]
    features = []
    for a in cols:
        avg = mean(a)
        c = [v-avg for v in a]
        e = sum(v*v for v in c)
        features.extend([avg, math.sqrt(e/len(c)), *[
            sum(c[i]*c[i-lag] for i in range(lag,len(c)))/e if e>1e-12 else 0.
            for lag in (5,10,20,30)]])
    return cols, features


def rep_count(cols, axis, sign):
    a = [v*sign for v in cols[axis]]
    lo, hi = quantile(a,.1), quantile(a,.9)
    if hi-lo < (.03 if axis<3 else 3):
        return 0
    low, high = lo+.25*(hi-lo), lo+.75*(hi-lo)
    start, peak, total = None, False, 0
    for i,v in enumerate(a):
        if start is not None and i-start>100:
            start,peak=None,False
        if v<=low:
            if start is not None and peak and i-start>=6:
                total+=1
            start,peak=i,False
        elif start is not None and v>=high:
            peak=True
    return total


def load(root):
    meta = {}
    with (root/'recordings.csv').open(newline='',encoding='utf-8') as f:
        for r in csv.DictReader(f):
            uid = r['record_uid']
            if uid in meta:
                raise ValueError('duplicate recording')
            meta[uid] = dict(label=r['activity_name'], subject=int(r['subject_row_index']),
                             reps=int(r['activity_reps']), incomplete=int(r['incomplete_data']),
                             n=int(r['master_sample_rows']), rows=[], bad=False, last=None)
    axes = ('accel_x_g','accel_y_g','accel_z_g','gyro_x_dps','gyro_y_dps','gyro_z_dps')
    with (root/'samples.csv').open(newline='',encoding='utf-8') as f:
        for r in csv.DictReader(f):
            m = meta[r['record_uid']]
            i,t = int(r['sample_index']),float(r['time_s'])
            x = tuple(float(r[k]) for k in axes)
            if (i!=len(m['rows'])+1 or r['activity_name']!=m['label'] or
                    not all(map(math.isfinite, (*x,t))) or
                    (m['last'] is not None and not .015<=t-m['last']<=.025)):
                m['bad']=True
            m['last']=t
            m['rows'].append(x)
    groups = dict(train=[],cal=[],test=[])
    excluded = dict(metadata=0,integrity=0)
    for m in meta.values():
        if m['incomplete'] or m['reps']<5:
            excluded['metadata']+=1
            continue
        if m['bad'] or len(m['rows'])!=m['n'] or m['n']<250:
            excluded['integrity']+=1
            continue
        m['cols'],m['v']=describe(m['rows'])
        s=m['subject']%5
        groups['test' if s==0 else 'cal' if s==1 else 'train'].append(m)
    return groups,excluded,sum(len(m['rows']) for m in meta.values())


def evaluate(train,cal,test):
    subjects=[{m['subject'] for m in g} for g in (train,cal,test)]
    if any(not s for s in subjects) or any(subjects[i]&subjects[j] for i in range(3) for j in range(i)):
        raise ValueError('empty or overlapping subjects')
    labels=sorted({m['label'] for m in train})
    if len(labels)<2 or any(m['label'] not in labels for m in cal+test):
        raise ValueError('missing training classes')
    center=[mean(m['v'][i] for m in train) for i in range(36)]
    scale=[max(1e-6,math.sqrt(mean((m['v'][i]-v)**2 for m in train))) for i,v in enumerate(center)]
    def norm(m): return [(v-c)/s for v,c,s in zip(m['v'],center,scale)]
    groups={y:[norm(m) for m in train if m['label']==y] for y in labels}
    def rank(m):
        z=norm(m)
        return sorted((min(mean((a-b)**2 for a,b in zip(z,w)) for w in g),y) for y,g in groups.items())
    def margin(p): return (p[1][0]-p[0][0])/max(p[1][0],1e-12)
    limits={}
    for y in labels:
        c=[rank(m) for m in cal if m['label']==y]
        c=[p for p in c if p[0][1]==y and p[0][0]<p[1][0]]
        if len(c)>=3:
            limits[y]=(quantile([p[0][0] for p in c],.9),quantile([margin(p) for p in c],.1))
    policies={}
    for y in labels:
        r=[m for m in train if m['label']==y]
        def error(k,sign): return mean(abs(rep_count(m['cols'],k,sign)-m['reps']) for m in r)
        mae,k,neg_sign=min((error(k,sign),k,-sign) for k in range(6) for sign in (1,-1))
        policies[y]=dict(axis=k,sign=-neg_sign,train_mae=mae)
    def count(m,y):
        p=policies[y]
        return rep_count(m['cols'],p['axis'],p['sign'])
    out=dict(sets=len(test),forced_correct=0,accepted=0,accepted_correct=0,forced_abs_error=0,
             oracle_abs_error=0,accepted_abs_error=0,forced_exact=0,forced_within_one=0,
             actual_reps=0,forced_reps=0,per_class={},policies=policies,limits=limits)
    for m in test:
        p=rank(m); d,y=p[0]; lim=limits.get(y)
        accepted=bool(lim and d<p[1][0] and d<=lim[0] and margin(p)>=lim[1])
        pred=count(m,y); err=abs(pred-m['reps']); correct=y==m['label']
        t=out['per_class'].setdefault(m['label'],dict(n=0,correct=0,accepted=0,accepted_correct=0,abs_error=0))
        t['n']+=1; t['correct']+=correct; t['accepted']+=accepted
        t['accepted_correct']+=accepted and correct; t['abs_error']+=err
        out['forced_correct']+=correct; out['accepted']+=accepted; out['accepted_correct']+=accepted and correct
        out['forced_abs_error']+=err; out['oracle_abs_error']+=abs(count(m,m['label'])-m['reps'])
        out['accepted_abs_error']+=err if accepted else 0; out['forced_exact']+=err==0
        out['forced_within_one']+=err<=1; out['actual_reps']+=m['reps']; out['forced_reps']+=pred
    return out


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('root',type=Path); a=p.parse_args()
    groups,excluded,n=load(a.root)
    print(json.dumps(dict(samples=n,excluded=excluded,groups={k:dict(sets=len(g),subjects=len({m['subject'] for m in g}))
                          for k,g in groups.items()},result=evaluate(**groups)),indent=2))


if __name__=='__main__': main()
