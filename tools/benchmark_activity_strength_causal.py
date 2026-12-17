"""V9 causal counting replay. Classification remains offline/presegmented."""
import argparse
import json
from pathlib import Path
from tools.benchmark_activity_recofit import load, mean, quantile
from whoop.accuracy.activity_repetitions import RepetitionReference


def count(cols, policy):
    counter = RepetitionReference(low=policy['low'], high=policy['high'],
                                  minimum=6, maximum=100)
    return sum(counter.consume(i, policy['sign'] * v) is not None
               for i, v in enumerate(cols[policy['axis']]))


def fit_policies(train):
    policies = {}
    for label in sorted({m['label'] for m in train}):
        group = [m for m in train if m['label'] == label]
        candidates = []
        for axis in range(6):
            for sign in (1, -1):
                low = quantile([quantile([v*sign for v in m['cols'][axis]], .1)
                                for m in group], .5)
                high = quantile([quantile([v*sign for v in m['cols'][axis]], .9)
                                 for m in group], .5)
                if high-low < (.03 if axis < 3 else 3):
                    continue
                p = dict(axis=axis, sign=sign, low=low+.25*(high-low),
                         high=low+.75*(high-low))
                mae = mean(abs(count(m['cols'], p)-m['reps']) for m in group)
                candidates.append((mae, axis, -sign, p))
        if not candidates:
            raise ValueError('no training policy for '+label)
        mae, _, _, p = min(candidates, key=lambda v: v[:3])
        policies[label] = dict(p, train_mae=mae)
    return policies


def evaluate(train, cal, test):
    subjects = [{m['subject'] for m in g} for g in (train, cal, test)]
    if any(not s for s in subjects) or any(subjects[i] & subjects[j]
                                          for i in range(3) for j in range(i)):
        raise ValueError('empty or overlapping subject groups')
    labels = sorted({m['label'] for m in train})
    if len(labels) < 2 or any(m['label'] not in labels for m in cal+test):
        raise ValueError('missing classes')
    n = 36
    center = [mean(m['v'][i] for m in train) for i in range(n)]
    scale = [max(1e-6, (mean((m['v'][i]-c)**2 for m in train))**.5)
             for i,c in enumerate(center)]
    def norm(m):
        return [(v-c)/s for v,c,s in zip(m['v'],center,scale)]
    groups = {y: [norm(m) for m in train if m['label']==y] for y in labels}
    def rank(m):
        z = norm(m)
        return sorted((min(mean((a-b)**2 for a,b in zip(z,w)) for w in g),y)
                      for y,g in groups.items())
    def margin(p):
        return (p[1][0]-p[0][0])/max(p[1][0],1e-12)
    limits = {}
    for y in labels:
        p = [rank(m) for m in cal if m['label']==y]
        p = [a for a in p if a[0][1]==y and a[0][0]<a[1][0]]
        if len(p)>=3:
            limits[y] = (quantile([a[0][0] for a in p],.9),
                         quantile([margin(a) for a in p],.1))
    policies = fit_policies(train)
    def empty():
        return dict(n=0, correct=0, accepted=0, accepted_correct=0, absolute_error=0)
    total = empty()
    total.update(accepted_absolute_error=0, exact=0, within_one=0)
    per_class = {}
    for m in test:
        p = rank(m)
        d,y = p[0]
        lim = limits.get(y)
        accepted = bool(lim and d<p[1][0] and d<=lim[0] and margin(p)>=lim[1])
        correct = y==m['label']
        err = abs(count(m['cols'], policies[y])-m['reps'])
        for out in (total, per_class.setdefault(m['label'],empty())):
            out['n']+=1
            out['correct']+=correct
            out['accepted']+=accepted
            out['accepted_correct']+=accepted and correct
            out['absolute_error']+=err
        total['accepted_absolute_error']+=err if accepted else 0
        total['exact']+=err==0
        total['within_one']+=err<=1
    return dict(result=total, per_class=per_class, policies=policies, limits=limits)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('root', type=Path)
    groups, excluded, n = load(p.parse_args().root)
    print(json.dumps(dict(samples=n, excluded=excluded, **evaluate(**groups)), indent=2))


if __name__ == '__main__':
    main()
