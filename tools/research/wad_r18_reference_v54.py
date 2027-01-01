"""Private read-only R18 summary coverage by coarse reference workout group."""
import argparse
from collections import Counter
import csv
from datetime import datetime, timezone, timedelta
import json
from pathlib import Path
import re
import sqlite3
import tempfile
import zipfile
from contextlib import closing

GROUPS = {
    "walking": "walking", "running": "running", "cycling": "cycling",
    "spin": "cycling", "elliptical": "elliptical", "rowing": "rowing",
    "weightlifting": "strength", "strength training": "strength",
    "functional fitness": "functional_fitness", "powerlifting": "strength",
}
COLUMNS = ("Workout start time", "Workout end time", "Cycle timezone", "Activity name")


class SummaryFailure(ValueError):
    """Only fixed diagnostic strings from the local summary guards."""


def check(ok, message):
    if not ok:
        raise SummaryFailure(message)


def epoch(text, zone):
    text, zone = text.strip(), zone.strip().upper()
    check(re.fullmatch(r"20\d\d-\d\d-\d\d \d\d:\d\d:\d\d", text), "timestamp syntax")
    dt = datetime.strptime(text, "%Y-%m-%d %H:%M:%S")
    offset = 0
    if zone not in ("UTC", "Z"):
        m = re.fullmatch(r"(?:UTC)?([+-])(\d\d):(\d\d)", zone)
        check(m is not None, "numeric timezone required")
        h, minute = int(m[2]), int(m[3])
        check(h <= 14 and minute < 60 and (h < 14 or minute == 0), "timezone range")
        offset = (h * 60 + minute) * (-1 if m[1] == "-" else 1)
    return int(dt.replace(tzinfo=timezone(timedelta(minutes=offset))).timestamp())


def references(stream):
    reader = csv.DictReader(stream, strict=True)
    names = reader.fieldnames or []
    check(len(set(names)) == len(names) and all(k in names for k in COLUMNS), "CSV schema")
    rows = []
    for row in reader:
        check(None not in row and all(x is not None for x in row.values()), "ragged CSV")
        a, b, z, label = (row[k] for k in COLUMNS)
        start, end = epoch(a, z), epoch(b, z)
        check(0 < end-start <= 86400 and len(rows) < 512, "reference bounds")
        rows.append((start, end, GROUPS.get(label.strip().casefold(), "other_or_unmapped")))
    rows.sort()
    check(rows and all(a[1] <= b[0] for a,b in zip(rows,rows[1:])), "empty/overlapping reference intervals")
    check(sum(b-a for a,b,_ in rows) <= 31*86400, "reference duration bound")
    return rows


def integer(value, lo, hi):
    return type(value) is int and lo <= value <= hi


def numeric(value, lo, hi):
    return type(value) in (int,float) and lo <= value <= hi


def row_evidence(unix, payload):
    try:
        x = json.loads(payload)
    except (ValueError, UnicodeError, TypeError):
        return None
    if not isinstance(x,dict) or not isinstance(x.get("header"),dict):
        return None
    h = x["header"]
    if not (integer(h.get("version"),18,18) and integer(h.get("unix"),unix,unix)
            and integer(h.get("subsecQ15"),0,32767) and integer(h.get("recordIndex"),0,0xffffffff)):
        return None
    c = x.get("activityClass")
    code = {0:"unknown",1:"walk",2:"run",255:"unavailable"}.get(c,"other_raw") if integer(c,0,255) else "missing_or_invalid"
    hr = numeric(x.get("heartRate"),35,220)
    motion = numeric(x.get("dynamicAccelG"),0,16)
    gravity = all(numeric(x.get(k),-16,16) for k in ("gravityXG","gravityYG","gravityZG"))
    steps = integer(x.get("stepCounter"),0,65535)
    cadence = integer(x.get("stepCadence"),0,255)
    return code,hr,motion,gravity,steps,cadence


def evaluate(db, refs):
    db.execute("PRAGMA query_only=ON")
    check(db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='history_sample'").fetchone(), "history_sample absent")
    grouped = {}
    total = 0
    for start,end,group in refs:
        out = grouped.setdefault(group,Counter())
        out.update(reference_intervals=1,reference_seconds=end-start)
        seen = joint = run = longest = 0
        prev = None
        for unix,payload in db.execute("SELECT unix,payload FROM history_sample WHERE unix>=? AND unix<? ORDER BY unix",(start,end)):
            total += 1
            check(total <= 2000000 and integer(unix,start,end-1) and (prev is None or unix > prev),"row order/range/bound")
            out["stored_rows"] += 1
            e = row_evidence(unix,payload)
            if e is None:
                out["unqualified_header_or_json_rows"] += 1
                run = 0
            else:
                seen += 1
                code,hr,motion,gravity,steps,cadence = e
                out["qualified_r18_rows"] += 1
                out["gait_"+code] += 1
                out.update(plausible_hr_rows=int(hr),dynamic_accel_rows=int(motion),gravity_xyz_rows=int(gravity),step_counter_rows=int(steps),raw_cadence_rows=int(cadence))
                if hr and motion:
                    joint += 1
                    run = run+1 if prev == unix-1 and run else 1
                    longest = max(longest,run)
                else:
                    run = 0
            prev = unix
        out["intervals_with_r18"] += int(seen>0)
        out["intervals_with_hr_and_motion"] += int(joint>0)
        out["intervals_with_full_hr_motion_row_coverage"] += int(joint==end-start)
        out["joint_hr_motion_rows"] += joint
        out["longest_consecutive_joint_integer_seconds"] = max(out["longest_consecutive_joint_integer_seconds"],longest)
    fields = ("reference_intervals","reference_seconds","stored_rows","unqualified_header_or_json_rows","qualified_r18_rows","gait_unknown","gait_walk","gait_run","gait_unavailable","gait_other_raw","gait_missing_or_invalid","plausible_hr_rows","dynamic_accel_rows","gravity_xyz_rows","step_counter_rows","raw_cadence_rows","intervals_with_r18","intervals_with_hr_and_motion","intervals_with_full_hr_motion_row_coverage","joint_hr_motion_rows","longest_consecutive_joint_integer_seconds")
    return {"format":"STRAP_WAD_R18_REFERENCE_V54","groups":{k:{f:v[f] for f in fields} for k,v in sorted(grouped.items())},"scope":"Unscoped decoded history_sample rows only; not wire CRC, conflict-safe R21, device attribution, calibrated cadence, full motion, rest labels, or sport accuracy. Reference labels grouped by exact names only. Unknown gait is not still. No source IDs, individual values or timestamps emitted."}


def main():
    from wad_reference_archive_v47 import prepare, failure_reason
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("vendor_zip",type=Path)
    p.add_argument("diagnostic_zip",type=Path)
    a=p.parse_args()
    try:
        with tempfile.TemporaryDirectory(prefix="strap_r18_private_") as tmp:
            csv_path,db_path=prepare(a.vendor_zip,a.diagnostic_zip,Path(tmp))
            with csv_path.open(encoding="utf-8-sig",newline="") as stream:
                refs=references(stream)
            with closing(sqlite3.connect(db_path.resolve().as_uri()+"?mode=ro",uri=True)) as db:
                report=evaluate(db,refs)
        print(json.dumps(report,indent=2))
    except (ValueError,OSError,sqlite3.Error,RuntimeError,zipfile.BadZipFile,csv.Error) as exc:
        reason=str(exc) if isinstance(exc,SummaryFailure) else "SQLite read failed" if isinstance(exc,sqlite3.Error) else failure_reason(exc)
        p.exit(1,"R18 coverage failed: "+reason+". No aggregate emitted.\n")


if __name__=="__main__":
    main()
