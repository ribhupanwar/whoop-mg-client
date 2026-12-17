"""V10 comparison: calibration selects lookback; test never tunes it.

Whole-set classification is still retrospective. Repetition events are causal.
Run with python -m tools.benchmark_activity_strength_adaptive DATA_ROOT.
"""
import argparse
import json
from pathlib import Path

from tools.benchmark_activity_recofit import load, mean, quantile
from tools.benchmark_activity_strength_causal import count, fit_policies
from whoop.accuracy.activity_repetitions_adaptive import AdaptiveRepetitionReference


def adaptive_count(cols, policy, lookback):
    if lookback == 0:
        return count(cols, policy)
    counter = AdaptiveRepetitionReference(low=policy["low"], high=policy["high"],
                                          minimum=6, maximum=100, lookback=lookback)
    return sum(counter.consume(i, policy["sign"] * v) is not None
               for i, v in enumerate(cols[policy["axis"]]))


def evaluate(train, cal, test):
    subjects = [{m["subject"] for m in g} for g in (train, cal, test)]
    if any(not s for s in subjects) or any(subjects[i] & subjects[j]
                                          for i in range(3) for j in range(i)):
        raise ValueError("empty or overlapping subject groups")
    labels = sorted({m["label"] for m in train})
    if len(labels) < 2 or any(m["label"] not in labels for m in cal + test):
        raise ValueError("missing classes")
    center = [mean(m["v"][i] for m in train) for i in range(36)]
    scale = [max(1e-6, mean((m["v"][i] - c)**2 for m in train)**.5)
             for i, c in enumerate(center)]

    def norm(m):
        return [(v-c)/s for v,c,s in zip(m["v"],center,scale)]

    groups = {y: [norm(m) for m in train if m["label"] == y] for y in labels}

    def rank(m):
        z = norm(m)
        return sorted((min(mean((a-b)**2 for a,b in zip(z,w)) for w in g), y)
                      for y,g in groups.items())

    def margin(p):
        return (p[1][0]-p[0][0])/max(p[1][0],1e-12)

    limits = {}
    for y in labels:
        p = [rank(m) for m in cal if m["label"] == y]
        p = [a for a in p if a[0][1] == y and a[0][0] < a[1][0]]
        if len(p) >= 3:
            limits[y] = (quantile([a[0][0] for a in p], .9),
                         quantile([margin(a) for a in p], .1))
    policies = fit_policies(train)

    def score(group, lookback):
        out = dict(n=len(group), correct=0, accepted=0, accepted_correct=0,
                   err=0, oracle_err=0, accepted_err=0, exact=0, within_one=0,
                   per_class={})
        for m in group:
            p = rank(m)
            d, y = p[0]
            lim = limits.get(y)
            accepted = bool(lim and d < p[1][0] and d <= lim[0] and margin(p) >= lim[1])
            err = abs(adaptive_count(m["cols"], policies[y], lookback) - m["reps"])
            t = out["per_class"].setdefault(m["label"], dict(n=0, err=0))
            t["n"] += 1
            t["err"] += err
            out["correct"] += y == m["label"]
            out["accepted"] += accepted
            out["accepted_correct"] += accepted and y == m["label"]
            out["err"] += err
            out["oracle_err"] += abs(adaptive_count(m["cols"], policies[m["label"]], lookback)
                                     - m["reps"])
            out["accepted_err"] += err if accepted else 0
            out["exact"] += err == 0
            out["within_one"] += err <= 1
        return out

    cal_errors = {w: score(cal, w)["err"] for w in (0,20,40,80)}
    selected = min(cal_errors, key=lambda w: (cal_errors[w], w))
    adaptive = min((w for w in cal_errors if w), key=lambda w: (cal_errors[w], w))
    return dict(cal_errors=cal_errors, selected=selected, adaptive=adaptive,
                baseline=score(test, 0), selected_test=score(test, selected),
                adaptive_test=score(test, adaptive), policies=policies)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("root", type=Path)
    groups, excluded, n = load(p.parse_args().root)
    print(json.dumps(dict(samples=n, excluded=excluded, **evaluate(**groups)), indent=2))


if __name__ == "__main__":
    main()
