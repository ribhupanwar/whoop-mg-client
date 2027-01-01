"""Reproduce the nine-subject wrist-only MHEALTH benchmark from local logs.
Run: python -m tools.benchmark_activity_mhealth /path/to/MHEALTHDATASET
No downloads, external inference, model installation or raw-row output.
"""
import argparse
from dataclasses import asdict
import json
import math
from pathlib import Path
from whoop.accuracy.activity_family import MHEALTH_DOMAIN, features, fit
from whoop.accuracy.activity_family_calibration import calibrate

LABELS = {1:'rest', 2:'rest', 3:'rest', 4:'walking', 5:'stairs', 6:'waist_bend',
          7:'arm_raise', 8:'crouch', 9:'cycling', 10:'running', 11:'running', 12:'unknown_jump'}
TRAIN, CALIBRATION, TEST = (2,3,4,5), (6,7), (8,9,10)


def windows(lines):
    """500 contiguous, same raw label rows at 50 Hz; null/invalid rows reset."""
    buf = []
    previous = None
    for line in lines:
        p = line.split()
        try:
            label = int(p[23]) if len(p) == 24 else 0
            values = [float(v) for v in p[14:20]]
        except (ValueError, IndexError):
            label, values = 0, []
        if label not in LABELS or len(values) != 6 or not all(map(math.isfinite, values)):
            previous, buf = None, []
            continue
        if label != previous:
            buf, previous = [], label
        buf.append([v/9.80665 if i < 3 else v for i,v in enumerate(values)])
        if len(buf) == 500:
            axes = [[sum(row[k] for row in buf[i:i+5])/5 for i in range(0,500,5)] for k in range(6)]
            v = features(axes)
            if v is not None:
                yield v, LABELS[label]
            buf = []


def evaluate(train, calibration, test):
    """Inputs are (subject, feature vector, label). Subjects must be disjoint."""
    train, calibration, test = map(list, (train, calibration, test))
    groups = [{r[0] for r in part} for part in (train, calibration, test)]
    if any(not g for g in groups) or groups[0]&groups[1] or groups[0]&groups[2] or groups[1]&groups[2]:
        raise ValueError("empty or overlapping subject split")
    known = [(v,y) for _,v,y in train if y != 'unknown_jump']
    model = fit(known, MHEALTH_DOMAIN)
    cal = [(v,y) for _,v,y in calibration if y != 'unknown_jump']
    policy = calibrate(model, cal, MHEALTH_DOMAIN)
    actual = list(model.labels)+['unknown_jump']
    predicted = list(model.labels)+['abstain']
    matrix = [[0]*len(predicted) for _ in actual]
    counts = dict(known=0, closed=0, known_accepted=0, known_correct=0, unknown=0, unknown_rejected=0)
    for _,v,y in test:
        ranks = model.rank(v, MHEALTH_DOMAIN)
        if ranks is None or y not in actual:
            raise ValueError("invalid test row")
        p = policy.decide(v, MHEALTH_DOMAIN)
        matrix[actual.index(y)][predicted.index(p or 'abstain')] += 1
        if y == 'unknown_jump':
            counts['unknown'] += 1
            counts['unknown_rejected'] += p is None
        else:
            counts['known'] += 1
            counts['closed'] += ranks[0][0] == y
            counts['known_accepted'] += p is not None
            counts['known_correct'] += p == y
    return dict(train=len(known), calibration=len(cal), test=len(test),
                actual=actual, predicted=predicted, confusion=matrix, **counts,
                limits={k:asdict(v) for k,v in policy.limits.items()})


def load(root, subjects):
    for subject in subjects:
        with (root / f'mHealth_subject{subject}.log').open(encoding='utf-8') as f:
            for vector, label in windows(f):
                yield subject, vector, label


if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('root', type=Path)
    a = p.parse_args()
    print(json.dumps(evaluate(load(a.root, TRAIN), load(a.root, CALIBRATION), load(a.root, TEST)), indent=2))
