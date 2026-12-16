"""Fixed public DSADS right-arm pilot. No STRAP production inference."""
import argparse
from collections import Counter, defaultdict
import hashlib
import json
import math
from pathlib import Path
import re

DOMAIN = "dsads-right-arm-25hz-five-second-hybrid-v1"
KNOWN = {14: "elliptical", 15: "cycling", 16: "cycling", 17: "rowing"}
UNKNOWN = {1: "unknown_sitting", 9: "unknown_walking", 12: "unknown_running",
           13: "unknown_stepper", 18: "unknown_jumping", 19: "unknown_basketball"}
TRAIN, CALIBRATION, TEST = (1, 2, 3, 4), (5, 6), (7, 8)
SEGMENTS = (11, 41)
LABELS = ("cycling", "elliptical", "rowing")


def path_for(a, p, s):
    return f"data/a{a:02d}/p{p}/s{s:02d}.txt"


def expected_paths():
    return {path_for(a, p, s): (a, p, s, KNOWN[a])
            for p in TRAIN+CALIBRATION+TEST for a in KNOWN for s in SEGMENTS} | {
        path_for(a, p, 11): (a, p, 11, UNKNOWN[a]) for p in TEST for a in UNKNOWN}


def mean(values):
    return sum(values)/len(values)


def describe(text):
    """One five-second original segment, no stitched or padded samples."""
    axes = [[] for _ in range(6)]
    lines = text.splitlines()
    if len(lines) != 125:
        raise ValueError("expected 125 rows")
    for line in lines:
        fields = line.split(',')
        if len(fields) != 45:
            raise ValueError("expected 45 columns")
        # Retain source units. Right-arm channels only; no other body sensors.
        row = [float(x) for x in fields[9:15]]
        if not all(map(math.isfinite, row)):
            raise ValueError("nonfinite motion sample")
        for axis, value in zip(axes, row):
            axis.append(value)
    return describe_axes(axes)


def describe_axes(axes):
    """Describe six validated 125-sample channels at 25 Hz."""
    down = [[sum(axis[j]*(min((i+1)*25, (j+1)*10)-max(i*25, j*10))
                 for j in range(i*25//10, ((i+1)*25+9)//10))/25
             for i in range(50)] for axis in axes]
    magnitude, directional = [], []
    for k in (0, 3):
        m = [math.sqrt(sum(v*v for v in t)) for t in zip(*down[k:k+3])]
        avg = mean(m)
        centered = [v-avg for v in m]
        energy = sum(v*v for v in centered)
        magnitude.extend((math.log1p(avg), math.log1p(math.sqrt(energy/50)),
                          math.log1p(math.sqrt(mean([(b-a)**2 for a,b in zip(m,m[1:])]))),
                          max(m)/(math.sqrt(mean([v*v for v in m]))+1e-9)))
        magnitude.extend(sum(centered[i]*centered[i-lag] for i in range(lag,50))/energy
                         if energy > 1e-12 else 0.0 for lag in (3,5,10,20))
        group = axes[k:k+3]
        center = [mean(a) for a in group]
        c = [[v-m for v in a] for a,m in zip(group,center)]
        energy = sum(v*v for a in c for v in a)
        total = sum(v*v for a in group for v in a)
        delta = sum((b-a)**2 for axis in group for a,b in zip(axis,axis[1:]))
        directional.extend((math.log1p(math.sqrt(total/125)), math.log1p(math.sqrt(energy/125)),
                            math.log1p(25*math.sqrt(delta/124)),
                            math.sqrt(energy/total) if total > 1e-12 else 0.0))
        directional.extend(sum(a[i]*a[i-lag] for a in c for i in range(lag,125))/energy
                           if energy > 1e-12 else 0.0 for lag in (6,13,25,50))
    result = magnitude+directional
    if not all(map(math.isfinite,result)):
        raise ValueError("nonfinite feature")
    return result


def validate_rows(rows):
    expected = expected_paths()
    seen = set()
    result = []
    for r in rows:
        path = r["path"]
        if path not in expected or path in seen:
            raise ValueError("unexpected or duplicate segment")
        if not re.fullmatch(r"[0-9a-f]{40}", r["git_blob_sha1"]):
            raise ValueError("missing source blob identity")
        v = r["features"]
        if len(v) != 32 or any(type(x) not in (int,float) or not math.isfinite(x) for x in v):
            raise ValueError("invalid features")
        seen.add(path)
        a,p,s,label = expected[path]
        result.append((a,p,s,label,v))
    if seen != set(expected):
        raise ValueError("incomplete fixed pilot manifest")
    return sorted(result, key=lambda r: (r[1],r[0],r[2]))


def evaluate(rows):
    """Fixed equal-view nearest exemplar; calibration subjects only for limits."""
    rows = validate_rows(rows)
    train = [r for r in rows if r[1] in TRAIN]
    cal = [r for r in rows if r[1] in CALIBRATION]
    test = [r for r in rows if r[1] in TEST]
    center = [mean([r[4][i] for r in train]) for i in range(32)]
    scale = [max(1e-6, math.sqrt(mean([(r[4][i]-m)**2 for r in train])))
             for i,m in enumerate(center)]
    def norm(r):
        return [(x-m)/s for x,m,s in zip(r[4],center,scale)]
    groups = {label:[norm(r) for r in train if r[3]==label] for label in LABELS}
    def rank(r):
        z = norm(r)
        scores = [(y,min(mean([(a-b)**2 for a,b in zip(z,x)]) for x in vectors))
                  for y,vectors in groups.items()]
        if not all(math.isfinite(d) for _,d in scores):
            raise ValueError("nonfinite distance")
        return sorted(scores,key=lambda v:(v[1],v[0]))
    def margin(ranks):
        return (ranks[1][1]-ranks[0][1])/max(ranks[1][1],1e-12)
    def quantile(values,q):
        return sorted(values)[math.ceil(len(values)*q)-1]
    correct = defaultdict(list)
    for r in cal:
        p = rank(r)
        if p[0][0]==r[3] and p[0][1]<p[1][1]:
            correct[r[3]].append((p[0][1],margin(p)))
    limits = {y:(quantile([v[0] for v in a],.9),quantile([v[1] for v in a],.1))
              for y,a in correct.items() if len(a)>=3}
    out = dict(domain=DOMAIN,train=len(train),calibration=len(cal),test=len(test),
               known=0,accepted=0,correct=0,forced_correct=0,unknown=0,unknown_rejected=0,
               per_class={},per_activity={},confusion={},
               correctly_ranked_calibration={y:len(correct[y]) for y in LABELS},
               calibrated_classes=sorted(limits))
    for r in test:
        p = rank(r)
        y = r[3]
        gate = limits.get(p[0][0])
        pred = p[0][0] if gate and p[0][1]<p[1][1] and p[0][1]<=gate[0] and margin(p)>=gate[1] else "unknown"
        is_known = y in LABELS
        if is_known:
            out["known"] += 1
            out["accepted"] += pred != "unknown"
            out["correct"] += pred == y
            out["forced_correct"] += p[0][0]==y
        else:
            out["unknown"] += 1
            out["unknown_rejected"] += pred == "unknown"
        for key,table in ((y,out["per_class"]),(str(r[0]),out["per_activity"])):
            t = table.setdefault(key,dict(n=0,accepted=0,correct=0,forced_correct=0,rejected=0))
            t["n"]+=1; t["accepted"]+=pred!="unknown"; t["rejected"]+=pred=="unknown"
            t["correct"]+=pred==y; t["forced_correct"]+=p[0][0]==y
        row = out["confusion"].setdefault(y,{})
        row[pred] = row.get(pred,0)+1
    return out


def load_root(root):
    for path in sorted(expected_paths()):
        content = (root / path).read_bytes()
        sha = hashlib.sha1(f"blob {len(content)}\0".encode()+content).hexdigest()
        yield {"path":path,"git_blob_sha1":sha,"features":describe(content.decode("utf-8"))}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--root",type=Path,help="directory containing extracted data/aXX/pX/sXX.txt")
    group.add_argument("--manifest",type=Path,help="fixed public source-blob/feature manifest")
    args = parser.parse_args()
    if args.root:
        rows = list(load_root(args.root))
    else:
        doc = json.loads(args.manifest.read_text(encoding="utf-8"))
        if doc["domain"] != DOMAIN:
            raise ValueError("wrong feature domain")
        rows = doc["rows"]
    print(json.dumps(evaluate(rows),indent=2,sort_keys=True))


if __name__ == "__main__":
    main()
