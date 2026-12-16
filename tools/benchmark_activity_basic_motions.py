"""Reproduce the independent research benchmark from local UEA .ts files.
Run from repository root: python -m tools.benchmark_activity_basic_motions TRAIN TEST
No downloads, training-data upload, or automatic model installation.
"""
import argparse
import json
from pathlib import Path
from whoop.accuracy.activity_family import BASIC_DOMAIN, features, fit


def read(path):
    rows = []
    for line in Path(path).read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith(("#", "@")):
            continue
        *channels, label = line.split(":")
        v = features([[float(x) for x in c.split(",")] for c in channels])
        if v is None or label not in ("Badminton", "Running", "Standing", "Walking"):
            raise ValueError("unexpected BasicMotions record")
        rows.append((v, label))
    return rows


def benchmark(train, test):
    model = fit(train, BASIC_DOMAIN)
    labels = model.labels
    confusion = [[0 for _ in labels] for _ in labels]
    correct = top3 = 0
    for v, label in test:
        ranks = model.rank(v, BASIC_DOMAIN)
        names = [name for name, _ in ranks]
        confusion[labels.index(label)][labels.index(names[0])] += 1
        correct += names[0] == label
        top3 += label in names[:3]
    f1 = [2*row[i]/(sum(row)+sum(r[i] for r in confusion))
          if sum(row)+sum(r[i] for r in confusion) else 0 for i, row in enumerate(confusion)]
    return {"train": len(train), "test": len(test), "labels": labels,
            "confusion": confusion, "correct": correct, "top3": top3,
            "macro_f1": sum(f1)/len(f1), "domain": BASIC_DOMAIN}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("train")
    parser.add_argument("test")
    args = parser.parse_args()
    print(json.dumps(benchmark(read(args.train), read(args.test)), indent=2))
