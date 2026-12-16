"""Compare native-rate directional and existing magnitude descriptors offline.

Usage: python -m tools.benchmark_activity_directional {mhealth,dsads} ROOT
MHEALTH: nine .log files. DSADS: extracted data/aXX/pX/sXX.txt tree (ROOT=data).
No fitted models, raw sensor rows, or labels are sent outside this process.
"""
import argparse
import json
import math
from pathlib import Path
from whoop.accuracy.activity_directional import features as directional
from whoop.accuracy.activity_family import features as magnitude

MHEALTH = (None,'rest','rest','rest','walking','stairs','waist_bend','arm_raise',
           'crouch','cycling','running','running','unknown_jump')
DSADS = (None,'rest','rest','rest','rest','stairs','stairs','rest','elevator_moving',
         'walking','walking','walking','running','stepper','elliptical',
         'cycling_horizontal','cycling_vertical','rowing','unknown_jump','unknown_basketball')


def describe(rows, hz):
    if len(rows) != hz*10 or any(len(r) != 6 for r in rows):
        raise ValueError('invalid window')
    axes = list(zip(*rows))
    # Exact overlap-weighted bin averages for nominal 25/50 Hz -> 10 Hz.
    # Integer clock units: input width=10, output width=hz.
    down = [[] for _ in axes]
    for i in range(100):
        lo, hi = i*hz, (i+1)*hz
        for k,a in enumerate(axes):
            down[k].append(sum(a[j]*(min(hi,(j+1)*10)-max(lo,j*10))
                               for j in range(lo//10,(hi+9)//10))/hz)
    old,new = magnitude(down),directional(axes,hz)
    if old is None or new is None:
        raise ValueError('nonfinite descriptor')
    return old,new


def mhealth_windows(lines):
    buf, previous = [], None
    for line in lines:
        p = line.split()
        try:
            label = int(p[23]) if len(p) == 24 else 0
            values = tuple(float(v)/(9.80665 if i<3 else 1) for i,v in enumerate(p[14:20]))
        except (ValueError,IndexError):
            label,values=0,()
        if not 1 <= label <= 12 or len(values)!=6 or not all(map(math.isfinite,values)):
            buf,previous=[],None
            continue
        if label!=previous:
            buf,previous=[],label
        buf.append(values)
        if len(buf)==500:
            yield MHEALTH[label],*describe(buf,50)
            buf=[]


def dsads_segment(lines):
    rows=[]
    for line in lines:
        p=line.strip().split(',')
        if len(p)!=45:
            raise ValueError('DSADS segment must have 45 columns')
        # Right arm only: zero-based accelerometer and gyro columns 9:15.
        values=tuple(float(v) for v in p[9:15])
        if not all(map(math.isfinite,values)):
            raise ValueError('invalid right arm sample')
        rows.append(values)
    if len(rows)!=125:
        raise ValueError('DSADS segment must have 125 rows')
    return rows


def load(root, dataset, subjects):
    for s in subjects:
        if dataset=='mhealth':
            with (root/f'mHealth_subject{s}.log').open(encoding='utf-8') as f:
                for y,old,new in mhealth_windows(f):
                    yield s,y,old,new
        elif dataset=='dsads':
            for a in range(1,20):
                directory=root/f'a{a:02d}'/f'p{s}'
                for i in range(1,61,2):
                    pair=[]
                    for j in (i,i+1):
                        with (directory/f's{j:02d}.txt').open(encoding='utf-8') as f:
                            pair.extend(dsads_segment(f))
                    yield s,DSADS[a],*describe(pair,25)
        else:
            raise ValueError('unknown dataset')


def mean(a):
    return sum(a)/len(a)


def evaluate(train,cal,test,feature_index):
    """Fixed k=1; train-only normalization, separate calibration subjects.

    No model artifact is produced. Distances/margins are not probabilities.
    """
    train,cal,test=map(list,(train,cal,test))
    sets=[{r[0] for r in part} for part in (train,cal,test)]
    if feature_index not in (2,3) or any(not s for s in sets) or any(
            sets[i]&sets[j] for i in range(3) for j in range(i)):
        raise ValueError('invalid or overlapping splits')
    def known(r): return not r[1].startswith('unknown_')
    tr=[r for r in train if known(r)]
    ca=[r for r in cal if known(r)]
    labels=sorted({r[1] for r in tr})
    if len(labels)<2 or not ca:
        raise ValueError('missing training/calibration classes')
    def v(r): return r[feature_index]
    center=[mean([v(r)[i] for r in tr]) for i in range(16)]
    scale=[max(1e-6,math.sqrt(mean([(v(r)[i]-m)**2 for r in tr]))) for i,m in enumerate(center)]
    def norm(r): return [(x-m)/s for x,m,s in zip(v(r),center,scale)]
    groups={y:[norm(r) for r in tr if r[1]==y] for y in labels}
    def rank(r):
        z=norm(r)
        return sorted([(y,min(mean([(a-b)**2 for a,b in zip(z,w)]) for w in groups[y]))
                       for y in labels],key=lambda p:(p[1],p[0]))
    def margin(p): return (p[1][1]-p[0][1])/max(p[1][1],1e-12)
    def quantile(a,q): return sorted(a)[math.ceil(len(a)*q)-1]
    correct={y:[] for y in labels}
    for r in ca:
        if r[1] not in correct: raise ValueError('unseen calibration class')
        p=rank(r)
        if p[0][0]==r[1] and p[0][1]<p[1][1]:
            correct[r[1]].append((p[0][1],margin(p)))
    limits={y:(quantile([d for d,_ in a],.9),quantile([m for _,m in a],.1))
            for y,a in correct.items() if len(a)>=3}
    out=dict(train=len(tr),calibration=len(ca),test=len(test),known=0,closed=0,
             accepted=0,correct=0,unknown=0,unknown_rejected=0,per_class={})
    for r in test:
        y=r[1]
        if known(r) and y not in groups: raise ValueError('unseen test class')
        p=rank(r); lim=limits.get(p[0][0]); prediction=None
        if lim and p[0][1]<p[1][1] and p[0][1]<=lim[0] and margin(p)>=lim[1]:
            prediction=p[0][0]
        t=out['per_class'].setdefault(y,dict(n=0,accepted=0,correct=0,forced=0))
        t['n']+=1; t['accepted']+=prediction is not None
        t['correct']+=prediction==y; t['forced']+=p[0][0]==y
        if known(r):
            out['known']+=1; out['closed']+=p[0][0]==y
            out['accepted']+=prediction is not None; out['correct']+=prediction==y
        else:
            out['unknown']+=1; out['unknown_rejected']+=prediction is None
    return out


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('dataset',choices=('mhealth','dsads'))
    p.add_argument('root',type=Path)
    a=p.parse_args()
    split=((2,3,4,5),(6,7),(8,9,10)) if a.dataset=='mhealth' else ((1,2,3,4),(5,6),(7,8))
    groups=[list(load(a.root,a.dataset,s)) for s in split]
    print(json.dumps(dict(dataset=a.dataset,magnitude=evaluate(*groups,2),
                          directional=evaluate(*groups,3)),indent=2))


if __name__=='__main__': main()
