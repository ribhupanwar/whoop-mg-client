#!/usr/bin/env python3
"""Inspect public Sleep-Accel HR/labels; never impute raw observations.

Downloads only HR/labels (not 2.2 GB motion). Cached source data stay outside git.
The report is signal compatibility evidence, NOT staging accuracy or WHOOP data.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import math
from pathlib import Path
import re
import statistics
import urllib.request

BASE = "https://physionet.org/files/sleep-accel/1.0.0/"


def get(relative, cache):
    path = cache / relative
    if not path.exists():
        for attempt in range(3):
            try:
                with urllib.request.urlopen(BASE + relative, timeout=30) as response:
                    data = response.read()
                break
            except (OSError, TimeoutError):
                if attempt == 2:
                    raise
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
    return path.read_bytes()


def audit(subject, cache):
    hr_path = f"heart_rate/{subject}_heartrate.txt"
    label_path = f"labels/{subject}_labeled_sleep.txt"
    raw = {name: get(name, cache) for name in (hr_path, label_path)}
    hr = [tuple(map(float, line.replace(',', ' ').split())) for line in raw[hr_path].decode().splitlines() if line.strip()]
    labels = [tuple(map(float, line.split())) for line in raw[label_path].decode().splitlines() if line.strip()]
    assert all(len(row) == 2 for row in hr + labels)
    assert all(math.isfinite(value) for row in hr + labels for value in row)
    starts = [int(t) for t, _ in labels]
    assert len(set(starts)) == len(starts), "duplicate label epoch"
    assert all(t == int(t) for t, _ in labels)
    start, end = min(starts), max(starts) + 30
    in_window = [(t, rate) for t, rate in hr if start <= t < end]
    valid = [(t, rate) for t, rate in in_window if 35 <= rate <= 220]
    seconds = {math.floor(t) for t, _ in valid}
    cadence = [b[0] - a[0] for a, b in zip(in_window, in_window[1:])]
    coverage = [sum(s in seconds for s in range(t, t + 30)) for t in starts]
    return {
        "subject_id": subject,
        "source_sha256": {name: hashlib.sha256(data).hexdigest() for name, data in raw.items()},
        "raw_hr_file_samples": len(hr),
        "hr_samples_within_label_span": len(in_window),
        "hr_valid_35_220_samples_within_label_span": len(valid),
        "hr_below_35_samples_within_label_span": sum(rate < 35 for _, rate in in_window),
        "hr_above_220_samples_within_label_span": sum(rate > 220 for _, rate in in_window),
        "valid_unique_hr_seconds_within_label_span": len(seconds),
        "label_span_seconds": end - start,
        "per_second_hr_coverage": len(seconds) / (end - start),
        "label_epochs": len(labels),
        "epochs_with_at_least_15_observed_hr_seconds": sum(n >= 15 for n in coverage),
        "maximum_observed_hr_seconds_in_label_epoch": max(coverage),
        "in_label_span_hr_timestamp_nonpositive_differences": sum(dt <= 0 for dt in cadence),
        "in_label_span_hr_timestamp_median_interval_s": statistics.median(cadence),
        "in_label_span_hr_timestamp_max_interval_s": max(cadence),
        "label_counts": {str(int(stage)): sum(s == stage for _, s in labels) for stage in sorted({s for _, s in labels})},
        "label_grid_gaps": sum(b - a != 30 for a, b in zip(starts, starts[1:])),
    }


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--cache", type=Path, required=True)
    p.add_argument("--output", type=Path, required=True)
    p.add_argument("--workers", type=int, default=4)
    args = p.parse_args()
    if not 1 <= args.workers <= 8:
        p.error("workers must be in 1..8")
    index = get("heart_rate/", args.cache / "index")
    subjects = sorted(set(re.findall(r'href="(\d+)_heartrate\.txt"', index.decode())))
    if not subjects:
        raise ValueError("no subjects in public index")
    with ThreadPoolExecutor(max_workers=args.workers) as pool:
        results = list(pool.map(lambda s: audit(s, args.cache), subjects))
    checksums = get("SHA256SUMS.txt", args.cache).decode()
    expected = {line.split()[1].lstrip("*").removeprefix("./"): line.split()[0] for line in checksums.splitlines() if line.strip()}
    for record in results:
        for path, digest in record["source_sha256"].items():
            if expected.get(path) != digest:
                raise ValueError(f"checksum mismatch or absent published checksum: {path}")
    report = {
        "evidence": "Observed public Apple Watch data; no WHOOP/STRAP hardware or classification validation",
        "dataset": "sleep-accel/1.0.0",
        "published_checksums_verified": True,
        "source_url": BASE,
        "method": "floor each native HR timestamp to seconds; no interpolation; inclusive 35..220 BPM; compare actual observed seconds with Swift 50% coverage rule",
        "participant_count": len(results),
        "nights_with_below_35_hr": sum(r["hr_below_35_samples_within_label_span"] > 0 for r in results),
        "nights_with_at_least_one_hr_valid_epoch": sum(r["epochs_with_at_least_15_observed_hr_seconds"] > 0 for r in results),
        "nights_passing_50_percent_second_coverage": sum(r["per_second_hr_coverage"] >= 0.5 for r in results),
        "total_label_epochs": sum(r["label_epochs"] for r in results),
        "total_hr_valid_epochs": sum(r["epochs_with_at_least_15_observed_hr_seconds"] for r in results),
        "participants": results,
    }
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, indent=2, allow_nan=False) + "\n")
    print(json.dumps({k:v for k,v in report.items() if k != "participants"}, indent=2))


if __name__ == "__main__":
    main()
