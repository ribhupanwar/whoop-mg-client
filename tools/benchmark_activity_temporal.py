"""Local-only temporal benchmark. Install CPU PyTorch separately; no download."""
import argparse
import json
import math
from pathlib import Path
from whoop.accuracy.activity_temporal import evaluate, resample

# Right lower arm only. Same MHEALTH labels/splits as V6; DSADS segments are
# evaluated individually, never assumed continuous with neighboring files.
MHEALTH=(None,'rest','rest','rest','walking','stairs','waist_bend','arm_raise',
         'crouch','cycling','running','running','unknown_jump')
DSADS=(None,'rest','rest','rest','rest','stairs','stairs','rest','elevator_moving',
       'walking','walking','walking','running','stepper','elliptical',
       'cycling_horizontal','cycling_vertical','rowing','unknown_jump','unknown_basketball')


def mhealth_windows(lines):
    buf,previous=[],None
    for line in lines:
        p=line.split()
        try:
            label=int(p[23]) if len(p)==24 else 0
            v=tuple(float(x)/(9.80665 if i<3 else 1) for i,x in enumerate(p[14:20]))
        except (ValueError,IndexError):
            label,v=0,()
        if not 1<=label<=12 or len(v)!=6 or not all(map(math.isfinite,v)):
            buf,previous=[],None
            continue
        if label!=previous:
            buf,previous=[],label
        buf.append(v)
        if len(buf)==500:
            yield MHEALTH[label],resample(buf,50,10)
            buf=[]


def dsads_segment(lines):
    rows=[]
    for line in lines:
        p=line.strip().split(',')
        if len(p)!=45:
            raise ValueError('DSADS segment must have 45 columns')
        rows.append(tuple(float(v) for v in p[9:15]))
    return resample(rows,25,5)


def load(root,dataset,subjects):
    for s in subjects:
        if dataset=='mhealth':
            with (root/f'mHealth_subject{s}.log').open(encoding='utf-8') as f:
                for y,x in mhealth_windows(f): yield s,y,x
        elif dataset=='dsads':
            for a in range(1,20):
                for i in range(1,61):
                    with (root/f'a{a:02d}'/f'p{s}'/f's{i:02d}.txt').open(encoding='utf-8') as f:
                        yield s,DSADS[a],dsads_segment(f)
        else:
            raise ValueError('unknown dataset')


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('dataset',choices=('mhealth','dsads'))
    p.add_argument('root',type=Path)
    a=p.parse_args()
    split=((2,3,4,5),(6,7),(8,9,10)) if a.dataset=='mhealth' else ((1,2,3,4),(5,6),(7,8))
    seconds=10 if a.dataset=='mhealth' else 5
    groups=[list(load(a.root,a.dataset,s)) for s in split]
    import torch
    torch.set_num_threads(1)
    print(json.dumps(dict(dataset=a.dataset,seconds=seconds,split=split,
                          counts=[len(g) for g in groups],result=evaluate(*groups,seconds=seconds)),indent=2))


if __name__=='__main__': main()
