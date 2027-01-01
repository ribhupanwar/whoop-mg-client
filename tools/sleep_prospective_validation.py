#!/usr/bin/env python3
"""Freeze and score local prospective sleep comparisons; never upload artifacts."""
import argparse
from contextlib import closing
from collections import Counter
from datetime import datetime, timezone
from hashlib import file_digest, sha256
import json
from pathlib import Path
import re
import sqlite3
import subprocess

from sleep_healthkit_reference import BUNDLE, Span, interval, load_reference, timeline, unix, wake_day

SCHEMA = "strap-sleep-prospective-v1"
SECOND = 10**6
HOUR = 3600 * SECOND
POLICY = {"min_overlap_seconds": 3600, "max_reference_seconds": 57600,
          "coverage_numerator": 4, "coverage_denominator": 5,
          "timezone": "Asia/Kolkata", "reference_bundle": BUNDLE,
          "mode": "binary-with-in-bed-boundaries"}


def write_private(path, content):
    path = path.resolve()
    if any((p / ".git").exists() for p in path.parents):
        raise ValueError("private output must be outside Git worktrees")
    with path.open("x", encoding="utf-8") as f:
        json.dump(content, f, sort_keys=True, indent=2)
        f.write("\n")


def read(path):
    return json.loads(path.read_bytes())


def digest(path):
    with path.open("rb") as f:
        return file_digest(f, "sha256").hexdigest()


def contract_hash(contract):
    return sha256(json.dumps(contract, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def freeze(baseline, candidate, after, now):
    if baseline == candidate or not all(re.fullmatch("[0-9a-f]{40}", r)
                                        for r in (baseline, candidate)):
        raise ValueError("need distinct full Git commit IDs")
    return {"schema": SCHEMA, "policy": POLICY, "freeze_at_us": unix(now),
            "not_before_us": max(unix(after), unix(now)),
            "revisions": {"baseline": baseline, "candidate": candidate}}


def covered(duration, length):
    return duration * POLICY["coverage_denominator"] >= length * POLICY["coverage_numerator"]


def intersection(a, b):
    return max(0, min(a.end, b.end) - max(a.start, b.start))


def verify_contract(contract):
    if (contract["schema"] != SCHEMA or contract["policy"] != POLICY or
            type(contract["freeze_at_us"]) is not int or
            type(contract["not_before_us"]) is not int or
            contract["not_before_us"] < contract["freeze_at_us"] or
            set(contract["revisions"]) != {"baseline", "candidate"} or
            len(set(contract["revisions"].values())) != 2 or
            not all(re.fullmatch("[0-9a-f]{40}", s) for s in contract["revisions"].values())):
        raise ValueError("invalid frozen evaluation contract")


def receipt_sessions(receipt, contract, arm, archive_hash, reference_hash):
    expected = {"schema": SCHEMA, "contract_sha256": contract_hash(contract),
                "revision": contract["revisions"][arm], "archive_sha256": archive_hash,
                "healthkit_sha256": reference_hash}
    if any(receipt.get(k) != v for k, v in expected.items()):
        raise ValueError(f"{arm}: replay receipt does not match frozen contract and archive")
    sessions = {}
    for row in receipt["sessions"]:
        boundary = interval(row["start"], row["end"], "session")
        if boundary in sessions:
            raise ValueError(f"{arm}: duplicate replay session")
        spans = []
        for v in row["binary_intervals"]:
            if v["label"] not in ("awake", "asleep"):
                raise ValueError(f"{arm}: invalid binary label")
            s = interval(v["start"], v["end"], v["label"])
            if s.start < boundary.start or s.end > boundary.end:
                raise ValueError(f"{arm}: label outside session")
            spans.append(s)
        sessions[boundary] = tuple(spans)
    return sessions


def binary_metrics(reference, prediction):
    """Measure only common, explicitly labeled time and report lost coverage."""
    pairs = Counter()
    i = j = 0
    while i < len(reference) and j < len(prediction):
        ref, pred = reference[i], prediction[j]
        both = intersection(ref, pred)
        if both and ref.label in ("awake", "asleep"):
            pairs[(ref.label, pred.label)] += both
        i += ref.end <= pred.end
        j += pred.end <= ref.end
    ref_labelled = sum(pairs.values())
    missing = sum(v for (_, p), v in pairs.items() if p == "unknown")
    conflict = sum(v for (_, p), v in pairs.items() if p == "conflict")
    evaluated = ref_labelled - missing - conflict
    fp_sleep = pairs[("awake", "asleep")]
    fn_sleep = pairs[("asleep", "awake")]
    return {"scored_seconds": evaluated / SECOND,
            "missing_prediction_seconds": missing / SECOND,
            "prediction_conflict_seconds": conflict / SECOND,
            "agreement": (evaluated - fp_sleep - fn_sleep) / evaluated if evaluated else None,
            "asleep_signed_seconds_common": (fp_sleep - fn_sleep) / SECOND if evaluated else None,
            "awake_signed_seconds_common": (fn_sleep - fp_sleep) / SECOND if evaluated else None,
            "ref_awake_scored_seconds": (pairs[("awake", "awake")] + fp_sleep) / SECOND,
            "ref_asleep_scored_seconds": (pairs[("asleep", "asleep")] + fn_sleep) / SECOND}


def score(contract, spans, sessions, archive_count):
    verify_contract(contract)
    # In Bed supplies its own reference boundaries. No first/last label heuristic.
    windows = [s for s in spans if s.label == "in_bed"]
    day_count = Counter(wake_day(s.end) for s in windows)
    owners = {arm: Counter(s for ref in windows for s in table if intersection(s, ref) >= HOUR)
              for arm, table in sessions.items()}
    for ref in windows:
        row = {"wake_day_ist": wake_day(ref.end), "reference_start_us": ref.start,
               "reference_end_us": ref.end}
        reason = None
        dt = ref.end - ref.start
        if ref.start < contract["not_before_us"]:
            reason = "pre_frozen_cutoff"
        elif not HOUR <= dt <= 16 * HOUR:
            reason = "reference_duration"
        elif day_count[row["wake_day_ist"]] != 1 or any(
                other != ref and intersection(ref, other) for other in windows):
            reason = "ambiguous_reference"
        if reason:
            yield dict(row, status=reason)
            continue
        # Count unique archive slots separated by whole epoch seconds.
        # ceil both endpoints for explicit [start,end); indexed fractional refs
        # cannot obtain an out-of-range sample at the preceding second.
        a, b = [(t + SECOND - 1) // SECOND for t in (ref.start, ref.end)]
        count = archive_count(a, b)
        row["raw_coverage"] = count / (b - a)
        if not covered(count, b - a):
            yield dict(row, status="raw_coverage_below_80_percent")
            continue
        ref_track = tuple(timeline(spans, ref.start, ref.end))
        known = sum(s.end - s.start for s in ref_track if s.label in ("awake", "asleep"))
        row["reference_label_coverage"] = known / dt
        if any(s.label == "conflict" for s in ref_track):
            yield dict(row, status="reference_label_conflict")
            continue
        if not covered(known, dt):
            yield dict(row, status="reference_label_coverage_below_80_percent")
            continue
        result = {}
        for arm, table in sessions.items():
            found = [s for s in table if intersection(s, ref) >= HOUR]
            if len(found) != 1 or owners[arm][found[0]] != 1:
                result[arm] = {"status": "no_unique_session", "candidate_count": len(found)}
                continue
            s = found[0]
            metrics = binary_metrics(ref_track, tuple(timeline(table[s], ref.start, ref.end)))
            unavailable = (metrics["missing_prediction_seconds"] or
                           metrics["prediction_conflict_seconds"])
            result[arm] = dict(metrics, status="incomplete_prediction" if unavailable else "paired",
                               start_vs_in_bed_signed_seconds=(s.start - ref.start) / SECOND,
                               end_vs_in_bed_signed_seconds=(s.end - ref.end) / SECOND,
                               time_in_bed_signed_seconds=(s.end - s.start - dt) / SECOND)
        yield dict(row, arms=result,
                   status="paired" if all(a["status"] == "paired" for a in result.values())
                   else "not_comparable")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    sub = p.add_subparsers(dest="command", required=True)
    frozen = sub.add_parser("freeze")
    for arg in ("baseline", "candidate", "after"):
        frozen.add_argument("--" + arg, required=True)
    frozen.add_argument("--output", type=Path, required=True)
    run = sub.add_parser("score")
    for arg in ("contract", "archive", "healthkit", "baseline", "candidate", "output"):
        run.add_argument("--" + arg, type=Path, required=True)
    run.add_argument("--contract-sha256", required=True)
    args = p.parse_args()
    if args.command == "freeze":
        c = freeze(args.baseline, args.candidate, args.after, datetime.now(timezone.utc).isoformat())
        for rev in c["revisions"].values():
            subprocess.run(["git", "cat-file", "-e", rev + "^{commit}"], check=True)
        write_private(args.output, c)
        print("Frozen contract SHA256:", contract_hash(c))
        return
    c = read(args.contract)
    verify_contract(c)
    if contract_hash(c) != args.contract_sha256:
        raise ValueError("contract does not match the independently saved freeze digest")
    path = args.archive.resolve(strict=True)
    wal = path.with_name(path.name + "-wal")
    if wal.exists() and wal.stat().st_size:
        raise ValueError("make a sealed SQLite snapshot first; WAL contains data")
    archive_hash = digest(path)
    reference_hash = digest(args.healthkit)
    sessions = {n: receipt_sessions(read(getattr(args, n)), c, n, archive_hash, reference_hash)
                for n in ("baseline", "candidate")}
    spans, ingestion = load_reference(args.healthkit)
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro&immutable=1", uri=True)) as db:
        rows = list(score(c, spans, sessions, lambda a, b: db.execute(
            "SELECT COUNT(DISTINCT unix) FROM history_sample WHERE unix>=? AND unix<?",
            (a, b)).fetchone()[0]))
    if digest(path) != archive_hash or (wal.exists() and wal.stat().st_size):
        raise ValueError("archive changed during scoring")
    if digest(args.healthkit) != reference_hash:
        raise ValueError("HealthKit reference changed during scoring")
    summary = dict(Counter(r["status"] for r in rows))
    write_private(args.output, {"schema": SCHEMA, "contract_sha256": contract_hash(c),
                  "archive_sha256": archive_hash, "healthkit_sha256": reference_hash, "ingestion": ingestion, "counts": summary,
                  "nights": rows})
    print("Night dispositions:", json.dumps(summary, sort_keys=True))


if __name__ == "__main__":
    main()
