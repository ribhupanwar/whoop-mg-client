"""Research-only fixed-clock MHEALTH motion episodes; not workout persistence.
Run: python -m tools.benchmark_activity_mhealth_stream /path/to/MHEALTHDATASET
Only training/calibration use label-aligned windows. Test labels are scoring only.
"""
import argparse
from dataclasses import dataclass
import json
import math
from pathlib import Path
import statistics

HZ, WIDTH = 50, 500
LABELS = ('unlabelled', 'rest', 'rest', 'rest', 'walking', 'stairs',
          'waist_bend', 'arm_raise', 'crouch', 'cycling', 'running',
          'running', 'unknown_jump')
TARGETS = ('walking', 'stairs', 'cycling', 'running')


@dataclass(frozen=True)
class Episode:
    label: str
    start: int
    end: int  # exclusive nominal sample index


def fixed_stream(lines, feature_fn):
    """Do not reset window timing for labels, null rows or invalid sensors."""
    windows, truth, block = [], [], []
    for index, line in enumerate(lines):
        p = line.split()
        try:
            raw = int(p[23]) if len(p) == 24 else -1
        except ValueError:
            raw = -1
        label = LABELS[raw] if 0 <= raw < len(LABELS) else 'invalid'
        if truth and truth[-1].label == label:
            truth[-1] = Episode(label, truth[-1].start, index + 1)
        else:
            truth.append(Episode(label, index, index + 1))
        try:
            row = tuple(float(x) / (9.80665 if k < 3 else 1)
                        for k, x in enumerate(p[14:20]))
        except ValueError:
            row = ()
        block.append(row if len(p) == 24 and len(row) == 6 and all(map(math.isfinite, row)) else None)
        if len(block) == WIDTH:
            vector = None
            if all(r is not None for r in block):
                axes = [[sum(block[i+j][k] for j in range(5))/5
                         for i in range(0, WIDTH, 5)] for k in range(6)]
                vector = feature_fn(axes)
            windows.append((index+1-WIDTH, index+1, vector))
            block = []
    return windows, truth


def episodes(windows, minimum=2, bridge=1):
    """Group fixed windows (start, end, predicted label, valid sensor).

    Only a later same-family decision can bridge an abstention. Never extend
    a trailing abstention, cross invalid data, or bridge a competing label.
    Defaults are exploratory, not STRAP's production workout thresholds.
    """
    if minimum < 1 or bridge < 0:
        raise ValueError('invalid episode policy')
    out, run, count, previous = [], None, 0, None

    def finish():
        nonlocal run, count
        if run is not None and count >= minimum:
            out.append(run)
        run, count = None, 0

    for start, end, label, valid in windows:
        if end-start != WIDTH or (previous is not None and start < previous):
            raise ValueError('invalid window order or width')
        if previous is not None and start != previous:
            finish()
        previous = end
        if not valid:
            finish()
        elif label in TARGETS:
            if run and run.label == label and start-run.end <= bridge*WIDTH:
                run = Episode(label, run.start, end)
                count += 1
            else:
                finish()
                run, count = Episode(label, start, end), 1
        elif label is not None or run is None or end-run.end > bridge*WIDTH:
            finish()
    finish()
    return out


def overlap(a, b):
    return max(0, min(a.end, b.end)-max(a.start, b.start))


def score(predicted, truth):
    """Greedy, deterministic, same-family one-to-one IoU >= 0.5 matching.

    Unmatched predictions are not necessarily false workouts: label zero is
    unannotated. Boundary errors describe matched events, not online latency.
    """
    reference = [x for x in truth if x.label in TARGETS]
    pairs = []
    for i, a in enumerate(predicted):
        for j, b in enumerate(reference):
            if a.label != b.label:
                continue
            common = overlap(a, b)
            union = a.end-a.start+b.end-b.start-common
            if union > 0 and 2*common >= union:
                pairs.append((-common/union, i, j))
    used_p, used_t, matches = set(), set(), []
    for _, i, j in sorted(pairs):
        if i not in used_p and j not in used_t:
            used_p.add(i)
            used_t.add(j)
            matches.append((predicted[i], reference[j]))
    exposure = dict.fromkeys(('correct', 'wrong_target', 'other_label', 'unlabelled', 'invalid'), 0)
    for a in predicted:
        for b in truth:
            key = ('correct' if a.label == b.label else 'wrong_target' if b.label in TARGETS
                   else b.label if b.label in ('unlabelled', 'invalid') else 'other_label')
            exposure[key] += overlap(a, b)
    def error(values):
        return {'mean_signed_s': statistics.mean(values),
                'mean_absolute_s': statistics.mean(map(abs, values))} if values else None
    return dict(truth=len(reference), predicted=len(predicted), matched=len(matches),
                onset=error([(a.start-b.start)/HZ for a,b in matches]),
                offset=error([(a.end-b.end)/HZ for a,b in matches]),
                exposure_s={k:v/HZ for k,v in exposure.items()},
                per_class={y:dict(truth=sum(x.label == y for x in reference),
                                  predicted=sum(x.label == y for x in predicted),
                                  matched=sum(a.label == y for a,b in matches)) for y in TARGETS})


def main():
    from tools.benchmark_activity_mhealth import load, TRAIN, CALIBRATION, TEST
    from tools.activity_online_report import online_report
    from whoop.accuracy.activity_family import features, MHEALTH_DOMAIN
    from whoop.accuracy.activity_family_neighbors import fit_neighbors
    from whoop.accuracy.activity_family_calibration import calibrate
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root', type=Path)
    args = parser.parse_args()
    # Fixed k=1 from the previously reported training-only selection.
    train = [(v,y) for _,v,y in load(args.root, TRAIN) if y != 'unknown_jump']
    cal = [(v,y) for _,v,y in load(args.root, CALIBRATION) if y != 'unknown_jump']
    policy = calibrate(fit_neighbors(train, MHEALTH_DOMAIN, 1), cal, MHEALTH_DOMAIN)
    results = []
    for subject in TEST:
        with (args.root / f'mHealth_subject{subject}.log').open(encoding='utf-8') as f:
            windows, truth = fixed_stream(f, features)
        predictions = [(a,b,policy.decide(v,MHEALTH_DOMAIN) if v is not None else None,
                        v is not None) for a,b,v in windows]
        results.append(dict(subject=subject, windows=len(windows),
                            invalid_windows=sum(v is None for _,_,v in windows),
                            unlabelled_s=sum(t.end-t.start for t in truth if t.label == 'unlabelled')/HZ,
                            baseline=score(episodes(predictions,1,0),truth),
                            temporal=score(episodes(predictions,2,1),truth),
                            online=online_report(predictions)))
    print(json.dumps(dict(train=len(train),calibration=len(cal),results=results), indent=2))


if __name__ == '__main__':
    main()
