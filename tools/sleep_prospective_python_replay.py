#!/usr/bin/env python3
"""Produce one local prospective score receipt using a clean, frozen Python checkout."""
import argparse
from contextlib import closing
import json
from pathlib import Path
import sqlite3
import subprocess
import sys

from sleep_healthkit_reference import IST, load_reference
from sleep_prospective_validation import (SCHEMA, SECOND, contract_hash, digest,
                                          read, verify_contract, write_private)


def replay(db, references, detect, stage, observe):
    sessions = {}
    for ref in references:
        # Same context extent as the earlier historical replay; don't tune by night.
        lo, hi = ref.start // SECOND - 4*3600, (ref.end + SECOND-1)//SECOND + 4*3600
        samples = []
        for t, payload in db.execute(
                "SELECT unix,payload FROM history_sample WHERE unix>=? AND unix<? ORDER BY unix",
                (lo, hi)):
            sample = json.loads(payload)
            # Old exports may not prove RR padding validity. Never fill it as valid.
            sample.setdefault("rrPaddingValid", False)
            samples.append(observe(t, json.dumps(sample))[0])
        for period in detect(samples, tz_offset=IST.utcoffset(None)):
            start, end = period.start_unix, period.end_unix + 1
            if min(end * SECOND, ref.end) - max(start * SECOND, ref.start) < 3600*SECOND:
                continue
            labels = []
            for seg in stage(samples, period).segments:
                a, b = max(seg.start_unix, start), min(seg.end_unix, end)
                if a < b and seg.stage in {"wake", "light", "deep", "rem"}:
                    labels.append({"start": a, "end": b,
                                   "label": "awake" if seg.stage == "wake" else "asleep"})
            entry = {"start": start, "end": end, "binary_intervals": labels}
            if sessions.setdefault((start,end), entry) != entry:
                raise ValueError("different labels for same session across replay windows")
    return [sessions[key] for key in sorted(sessions)]


def main():
    p = argparse.ArgumentParser(description=__doc__)
    for arg in ("worktree", "contract", "archive", "healthkit", "output"):
        p.add_argument("--"+arg, type=Path, required=True)
    p.add_argument("--arm", choices=("baseline", "candidate"), required=True)
    p.add_argument("--contract-sha256", required=True)
    args = p.parse_args()
    contract = read(args.contract)
    verify_contract(contract)
    if contract_hash(contract) != args.contract_sha256:
        raise ValueError("contract does not match the independently saved freeze digest")
    work = args.worktree.resolve(strict=True)

    def git(*command):
        return subprocess.check_output(["git","-C",str(work),*command], text=True).strip()

    rev = contract["revisions"][args.arm]

    def verify_source():
        if (Path(git("rev-parse", "--show-toplevel")).resolve() != work or
                git("rev-parse", "HEAD") != rev or
                git("status", "--porcelain", "--untracked-files=all", "--ignored=matching",
                    "--", "whoop", "tools/replay_sleep_wake_shadow.py")):
            raise ValueError("replay requires an exact frozen checkout with clean source paths")

    verify_source()
    # Resolve the existing adapter and implementation from the frozen worktree,
    # not the process CWD or the newer evaluation checkout.
    sys.path[:0] = [str(work/"tools"), str(work)]
    sys.dont_write_bytecode = True
    from replay_sleep_wake_shadow import observation
    from whoop.health import detect_sleep
    from whoop.sleep_stage import stage_sleep
    path = args.archive.resolve(strict=True)
    wal = path.with_name(path.name+"-wal")
    if wal.exists() and wal.stat().st_size:
        raise ValueError("make a sealed SQLite snapshot first; WAL contains data")
    archive_hash = digest(path)
    reference_hash = digest(args.healthkit)
    labels, _ = load_reference(args.healthkit)
    refs = [s for s in labels if s.label == "in_bed" and s.start >= contract["not_before_us"]
            and 3600*SECOND <= s.end-s.start <= 57600*SECOND]
    with closing(sqlite3.connect(path.as_uri()+"?mode=ro&immutable=1", uri=True)) as db:
        sessions = replay(db, refs, detect_sleep, stage_sleep, observation)
    if digest(path) != archive_hash or (wal.exists() and wal.stat().st_size):
        raise ValueError("archive changed during replay")
    if digest(args.healthkit) != reference_hash:
        raise ValueError("HealthKit reference changed during replay")
    verify_source()
    write_private(args.output, {"schema": SCHEMA, "revision": rev,
                  "contract_sha256": args.contract_sha256, "archive_sha256": archive_hash,
                  "healthkit_sha256": reference_hash, "runner": "python-detect_sleep-stage_sleep-IST", "sessions": sessions})
    print("Local replay sessions:", len(sessions))


if __name__ == "__main__":
    main()
