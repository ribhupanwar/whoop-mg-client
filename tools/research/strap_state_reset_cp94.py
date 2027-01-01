#!/usr/bin/env python3
"""Research-only gap-aware state reset, preserving detector scoring grid/context.
Synthetic probes plus bounded owner-authorized archive replay. No raw outputs.
Invoke against pinned STRAP checkout with CP91 and CP84 reproducers available.
"""
import argparse
import collections
import inspect
import json
import sys
import types
import pathlib
import shutil
import sqlite3
import tempfile
import zipfile
from whoop import continuous_activity_intelligence as activity
from whoop.continuous_activity_intelligence import detect_continuous_workouts
from whoop.revision_verification import hydrate_v18_payload
try:
    from strap_gap_replay_cp91 import split_on_missing, boundary_detector, signature, has_overlap
    from strap_activity_continuity_cp84 import row
except ImportError:
    from cp91_gap_replay import split_on_missing, boundary_detector, signature, has_overlap
    from cp84_activity_continuity import row


def state_reset_detector(reset_context=False):
    source = inspect.getsource(activity)
    old = "min_i = pos_map.get(last_emitted_end + 1, 0) if last_emitted_end > 0 else 0"
    new = 'min_i = __import__("bisect").bisect_right(ordered, last_emitted_end, key=lambda s: s.unix) if last_emitted_end > 0 else 0'
    old_loop = "    onset_miss = 0\n    for row in windows:\n        kind = row[2]"
    new_loop = """    onset_miss = 0
    gap_anchors = [ordered[i].unix for i in range(1, len(ordered)) if ordered[i].unix-ordered[i-1].unix-1 > max_pause_s]
    gap_i = 0
    for row in windows:
        crossed_gap = False
        while gap_i < len(gap_anchors) and row[0] >= gap_anchors[gap_i]:
            gap_i += 1
            crossed_gap = True
        if crossed_gap:
            _flush()
            onset_buf = []
            onset_miss = 0
        kind = row[2]"""
    assert source.count(old)==1 and source.count(old_loop)==1, "Pinned source changed"
    source = source.replace(old,new).replace(old_loop,new_loop)
    if reset_context:
        window_old = "    last_ev_u: int | None = None\n    while idx < len(ordered):\n        start_u = ordered[idx].unix"
        window_new = """    last_ev_u: int | None = None
    segment_breaks = [i for i in range(1, len(ordered)) if ordered[i].unix-ordered[i-1].unix-1 > max_pause_s]
    segment_i = 0
    while idx < len(ordered):
        while segment_i < len(segment_breaks) and idx >= segment_breaks[segment_i]:
            floor = segment_breaks[segment_i]
            lo_b = max(lo_b, floor)
            hi_b = max(hi_b, floor)
            latched_base = None
            last_ev_u = None
            segment_i += 1
        start_u = ordered[idx].unix"""
        assert source.count(window_old)==1, "Pinned scoring loop changed"
        source=source.replace(window_old,window_new)
    mod = types.ModuleType("strap_cp94_segment_context" if reset_context else "strap_cp94_state_reset_candidate")
    mod.__file__ = activity.__file__
    sys.modules[mod.__name__] = mod
    exec(compile(source,mod.__file__,"exec"),mod.__dict__)
    return mod.detect_continuous_workouts


def synthetic(detector, segment_detector):
    results=[]
    for block in (30,60,120):
        for gap in (0,30,90,300,3600):
            rows=[row(t) for i in range(4) for t in range(i*(block+gap),i*(block+gap)+block)]
            imu=[activity.R21SecondSummary(r.unix,.10,20.0) for r in rows]
            old=detect_continuous_workouts(rows,imu)
            new=detector(rows,imu)
            seg=segment_detector(rows,imu)
            bridges=lambda sessions: sum(any(s.start_unix<=a.unix and s.end_unix>=b.unix
                for a,b in zip(rows,rows[1:]) if b.unix-a.unix-1>90) for s in sessions)
            results.append(dict(block=block,gap=gap,old_sessions=len(old),new_sessions=len(new),
                                old_bridges=bridges(old),new_bridges=bridges(new),
                                seg_sessions=len(seg),seg_bridges=bridges(seg),same=signature(old)==signature(new),seg_same=signature(old)==signature(seg)))
    return results


def baseline_probe(detector):
    rows = [row(t) for i in range(4) for t in range(i*420,i*420+120)]
    imu = [activity.R21SecondSummary(r.unix,.10,20) for r in rows]
    original = detector.__globals__["_score_window"]
    values = []
    def wrapped(w,im,tag,hr):
        if (w[0].unix-100000)%420==0: values.append(hr)
        return original(w,im,tag,hr)
    detector.__globals__["_score_window"] = wrapped
    try:
        return {"baseline_at_synthetic_bout_start":values,
                "sessions":len(detector(rows,imu))}
    finally:
        detector.__globals__["_score_window"] = original


def load_rows(c, ranges):
    rows=[]
    for lo,hi in ranges:
        for u,p in c.execute("SELECT unix,payload FROM history_sample WHERE unix BETWEEN ? AND ? ORDER BY unix",(lo,hi)):
            r=hydrate_v18_payload(json.loads(p),u)
            if r is not None: rows.append(r)
    return rows


def audit(c, detector, segment_detector):
    c.execute("PRAGMA query_only=ON")
    c.execute("PRAGMA trusted_schema=OFF")
    gaps=c.execute("""WITH d AS (
       SELECT unix AS right_unix,LAG(unix) OVER (ORDER BY unix) AS left_unix
       FROM history_sample
    ) SELECT left_unix,right_unix FROM d WHERE right_unix-left_unix>90""").fetchall()
    counts=collections.Counter()
    bound=boundary_detector()
    for left,right in gaps:
        rows=load_rows(c,((left-899,left),(right,right+899)))
        counts["gap_cases"]+=1
        counts["hydrated_occurrences"]+=len(rows)
        comparisons={"original":detect_continuous_workouts(rows),
                     "chunk_split":split_on_missing(rows,detector=bound),
                     "state_reset":detector(rows),
                     "segment_context":segment_detector(rows)}
        original=comparisons["original"]
        for name,sessions in comparisons.items():
            counts[name+"_sessions"]+=len(sessions)
            counts[name+"_nonempty"]+=bool(sessions)
            counts[name+"_target_crossings"]+=any(s.start_unix<=left and s.end_unix>=right for s in sessions)
            counts[name+"_overlaps"]+=has_overlap(sessions)
            counts[name+"_changed_vs_original"]+=signature(sessions)!=signature(original)
        counts["state_reset_vs_chunk_split_different"]+=signature(comparisons["state_reset"])!=signature(comparisons["chunk_split"])
        counts["segment_context_vs_chunk_split_different"]+=signature(comparisons["segment_context"])!=signature(comparisons["chunk_split"])
    runs=c.execute("""WITH seq AS (
      SELECT unix,unix-ROW_NUMBER() OVER (ORDER BY unix) AS runkey FROM history_sample
    ) SELECT MIN(unix),MAX(unix) FROM seq GROUP BY runkey ORDER BY MIN(unix)""").fetchall()
    tiles=[(start,start+1799) for lo,hi in runs for start in range(lo,hi-1798,1800)]
    n=min(45,len(tiles))
    selected=[tiles[((2*i+1)*len(tiles))//(2*n)] for i in range(n)]
    controls=collections.Counter()
    for lo,hi in selected:
        rows=load_rows(c,((lo,hi),))
        if len(rows)!=1800 or any(b.unix-a.unix!=1 for a,b in zip(rows,rows[1:])):
            controls["excluded"]+=1
            continue
        old=detect_continuous_workouts(rows)
        new=detector(rows)
        seg=segment_detector(rows)
        controls["cases"]+=1
        controls["original_sessions"]+=len(old)
        controls["state_reset_sessions"]+=len(new)
        controls["changed_signature"]+=signature(old)!=signature(new)
        controls["segment_context_sessions"]+=len(seg)
        controls["segment_context_changed_signature"]+=signature(old)!=signature(seg)
    return dict(gap_cases=dict(sorted(counts.items())),controls=dict(sorted(controls.items())))


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive",type=pathlib.Path)
    args=parser.parse_args()
    detector=state_reset_detector()
    segment_detector=state_reset_detector(reset_context=True)
    print(json.dumps({"synthetic":synthetic(detector,segment_detector),
                      "synthetic_baseline_probe":{"state_reset":baseline_probe(detector),
                                                  "segment_context":baseline_probe(segment_detector)}},indent=2))
    with zipfile.ZipFile(args.archive) as z,tempfile.TemporaryDirectory(prefix="strap-cp94-") as d:
        names=z.namelist()
        assert names.count("history.sqlite")==1
        assert not any(n in names for n in ("history.sqlite-wal","history.sqlite-shm","history.sqlite-journal"))
        f=pathlib.Path(d,"history.sqlite").resolve()
        with z.open("history.sqlite") as inp,f.open("wb") as out:shutil.copyfileobj(inp,out,8*1024*1024)
        with sqlite3.connect(f.as_uri()+"?mode=ro&immutable=1",uri=True) as c:
            print(json.dumps(audit(c,detector,segment_detector),indent=2))


if __name__=="__main__":
    main()
