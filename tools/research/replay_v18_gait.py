"""Private, aggregate-only audit of V18 gait codes and cadence units.

Read only v18/*.jsonl in a local ZIP. No exports of timestamps, labels or rows.
The internal counter is a consistency check, not a ground-truth activity label.
"""
import argparse
from collections import Counter
from dataclasses import dataclass
import json
from pathlib import PurePosixPath
from statistics import mean, median
import zipfile


@dataclass(frozen=True)
class Sample:
    second: int
    index: int
    count: int
    code: int
    period: int


def parse(row):
    def integer(obj, name, limit):
        n = obj.get(name)
        if type(n) is not int or not 0 <= n <= limit:
            raise ValueError("Missing or invalid " + name)
        return n

    if not isinstance(row, dict) or not isinstance(row.get("header"), dict):
        raise ValueError("Expected a V18 object with a header")
    header = row["header"]
    if integer(header, "version", 255) != 18:
        raise ValueError("Wrong revision")
    return Sample(integer(header, "unix", 0xFFFFFFFF), integer(header, "recordIndex", 0xFFFFFFFF),
                  integer(row, "stepCounter", 65535), integer(row, "activityClass", 255),
                  integer(row, "stepCadence", 255))


def candidate_spm(period):
    """AN-000478, 50 Hz pedometer. A mathematical conversion, with no freshness claim."""
    if type(period) is not int or not 1 <= period <= 255:
        return None
    return 60 * 4 * 50 / period


def blocks():
    return {size: [] for size in (5, 10)}


def compare(data):
    """Compare each block total against both estimates of its step count."""
    if not data:
        return {"windows": 0}
    counts, raw, reciprocal = zip(*data)
    return {
        "windows": len(data),
        "counter_step_sum": sum(counts),
        "period_closer": sum(abs(c-p) < abs(c-r) for c, r, p in data),
        "raw_closer": sum(abs(c-r) < abs(c-p) for c, r, p in data),
        "raw_as_spm_step_sum": round(sum(raw), 3),
        "period_spm_step_sum": round(sum(reciprocal), 3),
        "raw_mae_steps_per_window": round(mean(abs(a-b) for a, b in zip(counts, raw)), 3),
        "period_mae_steps_per_window": round(mean(abs(a-b) for a, b in zip(counts, reciprocal)), 3),
    }


def replay(streams):
    codes, periods, pairs = Counter(), {1: [], 2: []}, Counter()
    results = {1: blocks(), 2: blocks()}
    count = rows = longest_flat = 0
    for stream in streams:
        count += 1
        previous = None
        flat = 0
        pending = blocks()
        for sample in stream:
            rows += 1
            codes[sample.code] += 1
            if sample.code in periods:
                periods[sample.code].append(sample.period)
            a, previous = previous, sample
            if a is None:
                continue
            consecutive = sample.second == a.second + 1 and sample.index == a.index + 1
            delta = sample.count - a.count
            if not consecutive:
                pairs["discontinuities"] += 1
            elif delta < 0:
                pairs["counter_decreases"] += 1
            elif delta == 0:
                pairs["flat"] += 1
            else:
                pairs["increases"] += 1
            same = a.code == sample.code
            held = (consecutive and delta == 0 and same and sample.code == 0
                    and sample.period > 0 and a.period == sample.period)
            flat = flat + 1 if held else 0
            longest_flat = max(flat, longest_flat)
            pairs["flat_unknown_same_nonzero_period"] += int(held)
            if consecutive and delta == 0 and sample.code in periods:
                pairs["flat_end_code_" + str(sample.code)] += 1
            # Do not allocate steps across gaps, count resets or gait transitions.
            # Keep zero-delta seconds inside sustained runs to avoid positive-only bias.
            if not (consecutive and delta >= 0 and same and sample.code in periods
                    and a.period > 0 and sample.period > 0):
                pending = blocks()
                continue
            for size, bucket in pending.items():
                bucket.append((delta, sample.period))
                if len(bucket) == size:
                    results[sample.code][size].append((
                        sum(n for n, _ in bucket),
                        sum(p for _, p in bucket) / 60,
                        sum(candidate_spm(p) for _, p in bucket) / 60))
                    bucket.clear()
        if previous is None:
            raise ValueError("Empty V18 member")
    if not count:
        raise ValueError("No V18 streams")
    return {"streams": count, "rows": rows, "raw_class_counts": dict(codes),
            "period_medians_by_code": {k: median(v) if v else None for k, v in periods.items()},
            "pair_counts": dict(pairs), "longest_flat_unknown_same_nonzero_period_s": longest_flat,
            "within_code_blocks": {k: {n: compare(b) for n, b in v.items()} for k, v in results.items()},
            "ground_truth": False, "sport_assignment": False}


def audit(path):
    with zipfile.ZipFile(path) as archive:
        files = [i for i in archive.infolist()
                 if PurePosixPath(i.filename).parent == PurePosixPath("v18")
                 and i.filename.endswith(".jsonl") and not i.is_dir()]
        if len({i.filename for i in files}) != len(files):
            raise ValueError("Duplicate V18 member")
        if sum(i.file_size for i in files) > 512 * 1024**2:
            raise ValueError("V18 input exceeds audit limit")

        def records(info):
            with archive.open(info) as member:
                while line := member.readline(65537):
                    if len(line) > 65536:
                        raise ValueError("Oversized V18 row")
                    if line.strip():
                        yield parse(json.loads(line))

        return replay(records(info) for info in files)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("zip_path")
    print(json.dumps(audit(parser.parse_args().zip_path), indent=2, sort_keys=True))
