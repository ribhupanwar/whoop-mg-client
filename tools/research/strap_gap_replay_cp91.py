#!/usr/bin/env python3
"""Bounded, read-only aggregate replay of an owner-authorized STRAP history ZIP.
No raw payloads, timestamps, classifications per wearer, or device IDs emitted.
Run against the pinned repository checkout. V18-only; no revision hydration.
"""
import argparse
import inspect
import sys
import types
import collections
import json
import pathlib
import shutil
import sqlite3
import tempfile
import zipfile
from whoop import continuous_activity_intelligence as activity
from whoop.continuous_activity_intelligence import detect_continuous_workouts
from whoop.revision_verification import hydrate_v18_payload


def split_on_missing(rows, max_missing=90, detector=detect_continuous_workouts):
    chunks = []
    for r in rows:
        if not chunks or r.unix-chunks[-1][-1].unix-1 > max_missing:
            chunks.append([])
        chunks[-1].append(r)
    return [s for chunk in chunks for s in detector(chunk)]


def boundary_detector():
    # Same lower-bound experiment as CP88, but use bisect on the existing
    # sorted rows instead of materializing a second timestamp list.
    source = inspect.getsource(activity)
    old = "min_i = pos_map.get(last_emitted_end + 1, 0) if last_emitted_end > 0 else 0"
    new = 'min_i = __import__("bisect").bisect_right(ordered, last_emitted_end, key=lambda s: s.unix) if last_emitted_end > 0 else 0'
    assert source.count(old) == 1, "Pinned detector changed"
    module = types.ModuleType("strap_cp91_boundary_candidate")
    module.__file__ = activity.__file__
    sys.modules[module.__name__] = module
    exec(compile(source.replace(old,new),module.__file__,"exec"),module.__dict__)
    return module.detect_continuous_workouts


def has_overlap(sessions):
    return any(a.end_unix>=b.start_unix for a,b in zip(sessions,sessions[1:]))


def signature(sessions):
    return [(s.start_unix,s.end_unix,s.sport) for s in sessions]


def audit(c):
    c.execute("PRAGMA query_only=ON")
    c.execute("PRAGMA trusted_schema=OFF")
    # Strictly bounded context: 900 s each side of each selected gap.
    gaps = c.execute("""WITH d AS (
       SELECT unix AS right_unix,LAG(unix) OVER (ORDER BY unix) AS left_unix
       FROM history_sample
    ) SELECT left_unix,right_unix FROM d WHERE right_unix-left_unix>90""").fetchall()
    counts = collections.Counter()
    detector = boundary_detector()
    for left,right in gaps:
        counts["target_gap_windows"] += 1
        rows = []
        for lo,hi in ((left-899,left),(right,right+899)):
            for u,p in c.execute("SELECT unix,payload FROM history_sample WHERE unix BETWEEN ? AND ? ORDER BY unix",(lo,hi)):
                counts["row_occurrences"] += 1
                r = hydrate_v18_payload(json.loads(p), u)
                if r is None:
                    counts["unhydrated_occurrences"] += 1
                    continue
                counts["hydrated_occurrences"] += 1
                counts["aux_present_occurrences"] += r.auxiliary_diagnostic_bytes is not None
                rows.append(r)
        counts["max_rows_per_case"] = max(counts["max_rows_per_case"],len(rows))
        if not rows:
            counts["empty_cases"] += 1
            continue
        original = detect_continuous_workouts(rows)
        split = split_on_missing(rows)
        bound = detector(rows)
        combined = split_on_missing(rows,detector=detector)
        counts["baseline_overlap_cases"] += has_overlap(original)
        counts["boundary_ablation_overlap_cases"] += has_overlap(bound)
        counts["combined_overlap_cases"] += has_overlap(combined)
        counts["boundary_ablation_changed_cases"] += signature(original)!=signature(bound)
        counts["combined_changed_cases"] += signature(original)!=signature(combined)
        counts["combined_session_occurrences"] += len(combined)
        counts["combined_target_crossing_cases"] += any(s.start_unix<=left and s.end_unix>=right for s in combined)
        counts["target_missing_seconds"] += right-left-1
        counts["baseline_target_missing_seconds_spanned"] += (right-left-1)*any(s.start_unix<=left and s.end_unix>=right for s in original)
        counts["baseline_session_occurrences"] += len(original)
        counts["split_session_occurrences"] += len(split)
        counts["baseline_nonempty_cases"] += bool(original)
        counts["split_nonempty_cases"] += bool(split)
        counts["baseline_target_gap_crossing_cases"] += any(s.start_unix<=left and s.end_unix>=right for s in original)
        counts["split_target_gap_crossing_cases"] += any(s.start_unix<=left and s.end_unix>=right for s in split)
        counts["baseline_any_missing_gt90_crossing_cases"] += any(
            s.start_unix<=a.unix and s.end_unix>=b.unix
            for s in original for a,b in zip(rows,rows[1:]) if b.unix-a.unix-1>90
        )
        counts["changed_case_output"] += signature(original)!=signature(split)
    # Deterministic, label-blind contiguous controls: nonoverlapping 1800-s
    # tiles selected at evenly spaced ranks across all eligible tiles.
    runs = c.execute("""WITH seq AS (
      SELECT unix, unix-ROW_NUMBER() OVER (ORDER BY unix) AS runkey FROM history_sample
    ) SELECT MIN(unix),MAX(unix) FROM seq GROUP BY runkey ORDER BY MIN(unix)""").fetchall()
    tiles = [(start,start+1799) for lo,hi in runs for start in range(lo,hi-1798,1800)]
    n = min(45,len(tiles))
    selected = [tiles[((2*i+1)*len(tiles))//(2*n)] for i in range(n)]
    controls = collections.Counter()
    controls["available_nonoverlapping_tiles"] = len(tiles)
    for lo,hi in selected:
        rows = []
        for u,p in c.execute("SELECT unix,payload FROM history_sample WHERE unix BETWEEN ? AND ? ORDER BY unix",(lo,hi)):
            r = hydrate_v18_payload(json.loads(p),u)
            if r is not None: rows.append(r)
        if len(rows)!=1800 or any(b.unix-a.unix!=1 for a,b in zip(rows,rows[1:])):
            controls["excluded_controls"] += 1
            continue
        original = detect_continuous_workouts(rows)
        revised = split_on_missing(rows,detector=detector)
        controls["evaluated_controls"] += 1
        controls["baseline_sessions"] += len(original)
        controls["combined_sessions"] += len(revised)
        controls["changed_outputs"] += signature(original)!=signature(revised)
        controls["baseline_overlap_cases"] += has_overlap(original)
        controls["combined_overlap_cases"] += has_overlap(revised)
    print(json.dumps({"gap_cases":dict(sorted(counts.items())),
                      "contiguous_controls":dict(sorted(controls.items()))}, indent=2))


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive",type=pathlib.Path)
    args=parser.parse_args()
    with zipfile.ZipFile(args.archive) as z, tempfile.TemporaryDirectory(prefix="strap-cp91-") as d:
        names=z.namelist()
        assert names.count("history.sqlite")==1, "Missing/ambiguous history snapshot"
        assert not any(n in names for n in ("history.sqlite-wal","history.sqlite-shm","history.sqlite-journal")), "Sidecar requires snapshot-aware verification"
        f=pathlib.Path(d,"history.sqlite").resolve()
        with z.open("history.sqlite") as inp,f.open("wb") as out:
            shutil.copyfileobj(inp,out,8*1024*1024)
        with sqlite3.connect(f.as_uri()+"?mode=ro&immutable=1",uri=True) as c:
            audit(c)


if __name__=="__main__":
    main()
