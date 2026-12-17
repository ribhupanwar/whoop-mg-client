"""Research-only causal gym stream windows; no production or device writes."""
import argparse
import csv
import json
import math
from collections import Counter
from pathlib import Path

AXES = ("A_x", "A_y", "A_z", "G_x", "G_y", "G_z")
REC_LABELS = {s.casefold(): s.casefold() for s in (
    "Adductor", "ArmCurl", "BenchPress", "LegCurl", "LegPress", "Riding",
    "RopeSkipping", "Running", "Squat", "StairsClimber", "Walking", "Null")}
REC_LABELS["null"] = "rest"
ULIFT_LABELS = ("squat", "push_up", "lunge", "jumping_jack", "bench_press",
                "good_morning", "dead_lift", "push_press", "back_squat",
                "arm_curl", "military_press", "bent_over_row", "burpee",
                "leg_raised_crunch", "lateral_raise")


class Windows:
    """Use fixed sample-count windows, never label-selected boundaries."""
    def __init__(self, size):
        if not isinstance(size, int) or size < 2:
            raise ValueError("invalid window size")
        self.size = size
        self.clear()

    def clear(self):
        self.values, self.labels = [], []

    def add(self, subject, label, values):
        self.values.append(values)
        self.labels.append(label)
        if len(self.values) != self.size:
            return None
        # Mixed labels are retrospective ground truth for abstention only;
        # neither labels nor markers are features or model inputs.
        target = self.labels[0] if len(set(self.labels)) == 1 else "unknown_transition"
        result = (subject, target, tuple(self.values))
        self.clear()
        return result


def recgym(lines, stats, *, size=100, position="wrist"):
    """20-Hz nominal, normalized six-axis wrist data; row order only."""
    reader = csv.DictReader(lines)
    required = {"Object", "Session", "Workout", "Position", *AXES}
    if not required.issubset(reader.fieldnames or []):
        raise ValueError("missing RecGym columns")
    window, previous = Windows(size), None
    for r in reader:
        if (r["Position"] or "").strip().casefold() != position.strip().casefold():
            continue
        key = ((r["Object"] or "").strip(), (r["Session"] or "").strip())
        if key != previous:
            window.clear()
            previous = key
        try:
            y = REC_LABELS[(r["Workout"] or "").strip().casefold()]
            v = tuple(float(r[k]) for k in AXES)
            if not all(key) or not all(map(math.isfinite, v)):
                raise ValueError("bad sample")
        except (KeyError, TypeError, ValueError):
            stats["invalid"] += 1
            window.clear()
            continue
        stats["samples"] += 1
        result = window.add(key[0], y, v)
        if result:
            yield result


def ulift(lines, subject, stats, *, size=250, max_gap_ms=1000):
    """Three axes; receipt-clock duplicates are retained, not resampled."""
    if max_gap_ms < 1:
        raise ValueError("invalid gap policy")
    window, last, active, first_in_window = Windows(size), None, None, None
    for row in csv.reader(lines):
        if len(row) != 5:
            raise ValueError("malformed uLift row")
        try:
            kind, stamp = int(row[0]), int(row[1])
            values = tuple(float(v) for v in row[2:])
        except ValueError as exc:
            raise ValueError("invalid uLift row") from exc
        if stamp < 0 or not all(map(math.isfinite, values)):
            raise ValueError("invalid uLift timestamp or values")
        if kind in (-1, -2):
            code = values[2]
            if values[:2] != (-1., -1.) or not code.is_integer() or not 0 <= code < len(ULIFT_LABELS):
                raise ValueError("invalid annotation")
            code = int(code)
            if kind == -1:
                if active is not None:
                    raise ValueError("overlapping workout markers")
                active = code
            else:
                if active != code:
                    raise ValueError("unmatched workout end")
                active = None
            stats["markers"] += 1
            continue
        if kind != 1:
            raise ValueError("unknown uLift row type")
        if last is not None:
            delta = stamp - last
            if delta == 0:
                stats["same_receipt_ms"] += 1
            if delta < 0 or delta > max_gap_ms:
                stats["clock_breaks"] += 1
                window.clear()
        last = stamp
        if not window.values:
            first_in_window = stamp
        stats["samples"] += 1
        y = "rest" if active is None else ULIFT_LABELS[active]
        result = window.add(subject, y, values)
        if result:
            span = stamp - first_in_window
            stats["window_span_ms_sum"] += span
            stats["windows"] += 1
            if span == 0:
                stats["zero_span_windows"] += 1
                continue
            yield result
    if active is not None:
        raise ValueError("unterminated workout")


def split(rows):
    """Deterministic subject-disjoint split; no session or window leakage."""
    subjects = sorted({r[0] for r in rows})
    if len(subjects) < 5:
        raise ValueError("at least five participants required")
    groups = {s: ("test" if i % 5 == 0 else "cal" if i % 5 == 1 else "train")
              for i, s in enumerate(subjects)}
    return [[r for r in rows if groups[r[0]] == part]
            for part in ("train", "cal", "test")]


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("dataset", choices=("recgym", "ulift"))
    p.add_argument("root", type=Path, help="RecGym.csv or uLift_sensor_dataset directory")
    p.add_argument("--position", default="wrist")
    p.add_argument("--samples", type=int)
    p.add_argument("--max-gap-ms", type=int, default=1000)
    p.add_argument("--epochs", type=int, default=40)
    p.add_argument("--ingest-only", action="store_true")
    a = p.parse_args()
    stats, rows = Counter(), []
    size = a.samples if a.samples is not None else (100 if a.dataset == "recgym" else 250)
    if a.dataset == "recgym":
        with a.root.open(newline="", encoding="utf-8-sig") as f:
            rows.extend(recgym(f, stats, size=size, position=a.position))
        channels, clock = 6, "nominal_20hz_row_order"
    else:
        for file in sorted(a.root.glob("*/*_whole.csv")):
            with file.open(newline="", encoding="utf-8-sig") as f:
                # Materialize a whole session before accepting its annotations.
                rows.extend(list(ulift(f, file.parent.name, stats, size=size,
                                       max_gap_ms=a.max_gap_ms)))
            stats["sessions"] += 1
        channels, clock = 3, "ble_receipt_ms_sample_count"
    groups = split(rows)
    report = dict(dataset=a.dataset, channels=channels, clock=clock,
                  window_samples=size, stats=dict(stats), groups=[
                      dict(subjects=len({r[0] for r in g}), windows=len(g),
                           labels=dict(Counter(r[1] for r in g))) for g in groups])
    if not a.ingest_only:
        import torch
        from whoop.accuracy.activity_temporal import evaluate
        torch.set_num_threads(1)
        report["result"] = evaluate(*groups, window_samples=size, channels=channels,
                                    epochs=a.epochs)
    print(json.dumps(report, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
