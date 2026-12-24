"""Read a detached STRAP history backup locally. Emit counts, never raw rows.

This audits the inputs to scoring. A row passing the RR prefilter is neither
an accepted NN beat nor a published estimate. Never run against a live WAL.
"""
from __future__ import annotations

import argparse
from collections import Counter
from contextlib import closing
import json
import math
from pathlib import Path
import sqlite3
import time


def admission(row: dict) -> str:
    hr = row.get("heartRate")
    motion = row.get("dynamicAccelG")
    temp = row.get("skinTempC")
    if type(hr) is not int or not 35 <= hr <= 220:
        return "invalid_hr"
    if motion is not None and (not math.isfinite(motion) or motion < 0):
        return "invalid_motion"
    if temp is not None and -20 <= temp < 25 and temp != 0 and motion is not None and motion < .005:
        return "cold_still"
    if not row.get("rrPaddingValid", True):
        return "bad_padding"
    if motion is not None and motion > .10:
        return "motion_above_quiet"
    if not any(type(rr) is int and 200 <= rr <= 3000 for rr in row.get("rrIntervalsMS") or []):
        return "no_in_range_rr"
    return "rr_candidate_unknown_motion" if motion is None else "rr_candidate_quiet"


def audit(path: Path, model: int, hours: int = 24) -> dict:
    if not 1 <= hours <= 168:
        raise ValueError("window must be 1–168 hours")
    if any(Path(str(path) + suffix).exists() for suffix in ("-wal", "-journal")):
        raise ValueError("use a detached checkpointed backup")
    started = time.perf_counter()
    with closing(sqlite3.connect(path.resolve().as_uri() + "?mode=ro&immutable=1", uri=True)) as db:
        tables = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
        end = db.execute("SELECT max(unix) FROM history_sample").fetchone()[0]
        if not end or end <= 0:
            raise ValueError("no positive archive tail")
        bounds = (end - hours * 3600 + 1, end)
        counts = Counter()
        minutes = set()
        candidates = set()
        for stamp, blob in db.execute(
            "SELECT unix,payload FROM history_sample WHERE unix BETWEEN ? AND ?", bounds
        ):
            try:
                row = json.loads(blob)
                if row["header"]["unix"] != stamp:
                    counts["key_mismatch"] += 1
                    continue
                reason = admission(row)
            except (ValueError, TypeError, AttributeError, KeyError):
                counts["malformed"] += 1
                continue
            counts[reason] += 1
            minutes.add(stamp // 60)
            if reason.startswith("rr_candidate"):
                candidates.add(stamp // 60)
        report = {
            "window_seconds": hours * 3600, "persisted_seconds": counts.total(),
            "absent_seconds": hours * 3600 - counts.total(),
            "rr_prefilter": dict(counts), "represented_minutes": len(minutes),
            "minutes_with_rr_candidate": len(candidates),
            "persisted_stress": None, "published": None,
        }
        if "stress_minute" in tables:
            outcomes = Counter()
            for version, stamp, blob in db.execute(
                "SELECT model_version,unix,payload FROM stress_minute WHERE unix BETWEEN ? AND ?", bounds
            ):
                if version != model:
                    outcomes["incompatible_model"] += 1
                    continue
                try:
                    row = json.loads(blob)
                    if row["unix"] != stamp:
                        outcomes["key_mismatch"] += 1
                    elif row["method"] == "unavailable" or row["confidence"] == "none":
                        outcomes["unavailable"] += 1
                    elif row["estimated"]:
                        outcomes["provisional"] += 1
                    elif not 0 <= row["index"] <= 3:
                        outcomes["invalid_score"] += 1
                    elif row["method"].startswith("HR-only") and row["measuredDurationSeconds"] <= 1:
                        outcomes["sparse_hr"] += 1
                    else:
                        outcomes["candidate_all_scopes"] += 1
                except (ValueError, TypeError, AttributeError, KeyError):
                    outcomes["malformed"] += 1
            report["persisted_stress"] = dict(outcomes)
        report["elapsed_ms"] = round(1000 * (time.perf_counter() - started), 2)
        return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("backup", type=Path)
    parser.add_argument("--model", type=int, default=2)
    parser.add_argument("--hours", type=int, default=24)
    args = parser.parse_args()
    print(json.dumps(audit(args.backup, args.model, args.hours), indent=2))
