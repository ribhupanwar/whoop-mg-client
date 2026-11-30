#!/usr/bin/env python3
"""Read-only paired WHOOP/STRAP research benchmark. No production score changes.

CSV columns: night,strap_spo2_candidate,whoop_spo2,spo2_windows,
strap_resp_rpm,whoop_resp_rpm,rr_coverage
Empty measurement cells are excluded. Data stays local; never commit captures.
"""
import argparse
import csv
import json
import math
from pathlib import Path


def number(row, key):
    value = (row.get(key) or "").strip()
    if not value:
        return None
    try:
        n = float(value)
    except ValueError as exc:
        raise ValueError(f"{key}: invalid number {value!r}") from exc
    if not math.isfinite(n):
        raise ValueError(f"{key}: non-finite value")
    return n


def stats(pairs):
    if not pairs:
        return {"n": 0, "mae": None, "bias": None, "correlation": None}
    errors = [a - b for a, b in pairs]
    n = len(pairs)
    a_mean = sum(a for a, _ in pairs) / n
    b_mean = sum(b for _, b in pairs) / n
    aa = sum((a - a_mean) ** 2 for a, _ in pairs)
    bb = sum((b - b_mean) ** 2 for _, b in pairs)
    cov = sum((a - a_mean) * (b - b_mean) for a, b in pairs)
    return {"n": n, "mae": round(sum(map(abs, errors)) / n, 4),
            "bias": round(sum(errors) / n, 4),
            "correlation": round(cov / math.sqrt(aa * bb), 4) if aa > 0 and bb > 0 else None}


def evaluate(rows, min_n=12):
    spo2, respiration = [], []
    seen = set()
    excluded = {"spo2": {}, "respiration": {}}

    def reject(kind, reason):
        bucket = excluded[kind]
        bucket[reason] = bucket.get(reason, 0) + 1

    for row in rows:
        night = (row.get("night") or "").strip()
        if not night or night in seen:
            raise ValueError(f"Missing or duplicate night: {night!r}")
        seen.add(night)
        s, w = number(row, "strap_spo2_candidate"), number(row, "whoop_spo2")
        windows = number(row, "spo2_windows")
        if s is None or w is None:
            reject("spo2", "missing_pair")
        elif not (70 <= s <= 100 and 70 <= w <= 100):
            reject("spo2", "out_of_range")
        elif windows is None or windows < 3 or windows != int(windows):
            reject("spo2", "insufficient_windows")
        else:
            spo2.append((s, w))
        s, w = number(row, "strap_resp_rpm"), number(row, "whoop_resp_rpm")
        coverage = number(row, "rr_coverage")
        if s is None or w is None:
            reject("respiration", "missing_pair")
        elif not (6 <= s <= 35 and 6 <= w <= 35):
            reject("respiration", "out_of_range")
        elif coverage is None or not 0.8 <= coverage <= 1:
            reject("respiration", "insufficient_rr_coverage")
        else:
            respiration.append((s, w))
    return {
        "scope": "research-only; WHOOP comparison is not independent clinical ground truth",
        "nights_input": len(seen),
        "spo2": {**stats(spo2), "eligible_for_comparison": len(spo2) >= min_n,
                 "reference_author_mae": 0.53, "excluded": excluded["spo2"]},
        "respiration": {**stats(respiration), "eligible_for_comparison": len(respiration) >= min_n,
                        "reference_author_mae": 0.16, "excluded": excluded["respiration"]},
        "note": "Reference MAEs are published one-wearer research, not STRAP validation thresholds."
    }


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("csv_file", type=Path)
    p.add_argument("--min-nights", type=int, default=12)
    args = p.parse_args()
    if args.min_nights < 2:
        p.error("--min-nights must be >= 2")
    with args.csv_file.open(newline="", encoding="utf-8-sig") as f:
        rows = list(csv.DictReader(f))
    print(json.dumps(evaluate(rows, args.min_nights), indent=2))


if __name__ == "__main__":
    main()
