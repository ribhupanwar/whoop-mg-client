"""V337 research-only boundary proposal audit; no production integration.

Compare duration-adaptive motion proposals against annotated exercise intervals.
Input is a JSON list of measured runs, each containing times, energy and truth.
Energy must be computed independently of annotations. Thresholds are fixed,
not fitted on held-out data. Run boundaries are never bridged.
"""
import argparse
import json
import math
import statistics


def proposals(times, energy, floor=0.05, multiplier=2.0, minimum=3.0):
    if len(times) != len(energy):
        raise ValueError("length mismatch")
    if not times:
        return []
    if any(not math.isfinite(x) for x in times + energy):
        raise ValueError("nonfinite input")
    if any(x < 0 for x in energy):
        raise ValueError("negative energy")
    if any(b <= a for a, b in zip(times, times[1:])):
        raise ValueError("nonmonotonic time")
    if len(times) < 2:
        return []
    dt = statistics.median(b-a for a,b in zip(times,times[1:]))
    if dt > 1:
        raise ValueError("expected energy samples at least once per second")
    threshold = max(floor, sorted(energy)[len(energy)//5]*multiplier)
    out = []
    start = None
    for i, (t, e) in enumerate(zip(times, energy)):
        if start is not None and (e < threshold or t-times[i-1] > 1.5*dt):
            end = times[i-1]+dt
            if end-start >= minimum:
                out.append((start,end))
            start = None
        if e >= threshold and start is None:
            start = t
    if start is not None and times[-1]+dt-start >= minimum:
        out.append((start,times[-1]+dt))
    return out


def audit(runs):
    truth_count = proposal_count = matched = 0
    for run in runs:
        pred = proposals(run["times"], run["energy"])
        truth = run["truth"]
        if any(not math.isfinite(a) or not math.isfinite(b) or b<=a for a,b in truth):
            raise ValueError("invalid truth interval")
        truth_count += len(truth)
        proposal_count += len(pred)
        pairs = []
        for i,(a,b) in enumerate(pred):
            for j,(c,d) in enumerate(truth):
                overlap = max(0,min(b,d)-max(a,c))
                iou = overlap/(b-a+d-c-overlap)
                if iou >= .5:
                    pairs.append((iou,i,j))
        p,t = set(),set()
        for _,i,j in sorted(pairs,reverse=True):
            if i not in p and j not in t:
                p.add(i)
                t.add(j)
        matched += len(p)
    return {"truth":truth_count,"proposals":proposal_count,"matched":matched,
            "recall":matched/max(1,truth_count),
            "precision":matched/max(1,proposal_count),"productionEligible":False}


def self_test():
    assert proposals(list(range(8)),[0,1,1,1,0,0,0,0]) == [(1,4)]
    assert proposals([0,1,2,10,11,12],[1]*6) == []
    assert audit([{"times":list(range(8)),"energy":[0,1,1,1,0,0,0,0],
                   "truth":[[1,4]]}])["matched"] == 1


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input",nargs="?")
    parser.add_argument("--self-test",action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test()
        print("synthetic checks passed")
    elif args.input:
        with open(args.input,encoding="utf-8") as f:
            print(json.dumps(audit(json.load(f)),allow_nan=False))
    else:
        parser.error("provide input or --self-test")
