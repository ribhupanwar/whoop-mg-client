"""Offline workout-log cross-checks for native MG research; no vendor requests.

Hevy CSV start/end fields bound a workout, NOT individual sets.
Boostcamp inputs use a STRAP-defined, manually prepared log schema, NOT a
claimed vendor export. Plans, unknown labels and log-only records never
become motion ground truth. The existing V306 independent annotations
remain authoritative. A match is corroboration, not native frame validation.
"""
import argparse
from collections import Counter
import csv
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import re
from zoneinfo import ZoneInfo

MAX_BYTES = 32_000_000
MAX_ROWS = 100_000
NATIVE_LABELS = {"squat", "chest_press", "shoulder_press", "lateral_raise"}
NEGATIVE = {"rest", "walking", "other"}
# Conservative exact aliases; do not flatten incline, decline, machine,
# front-squat or other movement variants into a different exercise.
ALIASES = {
    "squat": "squat", "squat (barbell)": "squat", "back squat": "squat",
    "barbell back squat": "squat", "barbell squat": "squat",
    "bench press": "chest_press", "bench press (barbell)": "chest_press",
    "barbell bench press": "chest_press", "flat bench press": "chest_press",
    "bench press (dumbbell)": "chest_press", "dumbbell bench press": "chest_press",
    "shoulder press": "shoulder_press", "shoulder press (dumbbell)": "shoulder_press",
    "dumbbell shoulder press": "shoulder_press", "overhead press": "shoulder_press",
    "overhead press (barbell)": "shoulder_press", "barbell overhead press": "shoulder_press",
    "lateral raise": "lateral_raise", "lateral raise (dumbbell)": "lateral_raise",
    "dumbbell lateral raise": "lateral_raise",
    "bicep curl": "arm_curl", "bicep curl (dumbbell)": "arm_curl",
    "leg press": "leg_press", "leg curl": "leg_curl",
    "running": "running", "walking": "walking", "cycling": "cycling",
    "elliptical": "elliptical", "rowing": "rowing",
    "jump rope": "rope_skipping", "rope skipping": "rope_skipping",
    "stair climber": "stair_climber",
}
SOURCES = {"hevy-csv", "boostcamp-manual-v1"}


def canonical(name):
    if not isinstance(name, str):
        raise ValueError("exercise name must be text")
    return ALIASES.get(" ".join(name.casefold().strip().split()))


def _load(path):
    if not 0 < path.stat().st_size <= MAX_BYTES:
        raise ValueError("unexpected input file size")
    data = path.read_bytes()
    if len(data) > MAX_BYTES:
        raise ValueError("input file grew")
    return data


def _digest(data):
    return hashlib.sha256(data).hexdigest()


def _integer(value, name, minimum=0, maximum=1000, optional=False):
    if optional and (value is None or value == ""):
        return None
    if type(value) is int:
        n = value
    elif isinstance(value, str) and re.fullmatch(r"[0-9]+", value):
        n = int(value)
    else:
        raise ValueError("invalid " + name)
    if not minimum <= n <= maximum:
        raise ValueError("out of range " + name)
    return n


def _timestamp(value, zone):
    if not isinstance(value, str) or not value.strip():
        raise ValueError("missing workout timestamp")
    value = value.strip()
    dt = None
    if re.match(r"^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}", value):
        try:
            dt = datetime.fromisoformat(value.replace("Z", "+00:00"))
        except ValueError:
            pass
    if dt is None:
        for fmt in ("%d %b %Y, %H:%M", "%b %d, %Y, %I:%M %p"):
            try:
                dt = datetime.strptime(value, fmt)
                break
            except ValueError:
                pass
    if dt is None:
        raise ValueError("unrecognized workout timestamp")
    if dt.tzinfo is None:
        if zone is None:
            raise ValueError("explicit IANA timezone required for naive timestamp")
        candidates = set()
        for fold in (0, 1):
            utc = dt.replace(tzinfo=zone, fold=fold).astimezone(timezone.utc)
            if utc.astimezone(zone).replace(tzinfo=None) == dt:
                candidates.add(utc)
        if len(candidates) != 1:
            raise ValueError("ambiguous or nonexistent local timestamp")
        dt = candidates.pop()
    return dt.astimezone(timezone.utc)


def _row(number, name, reps, status, start, end, set_index):
    if not isinstance(name, str) or not name.strip() or len(name) > 300:
        raise ValueError("invalid exercise name")
    if end <= start:
        raise ValueError("invalid workout interval")
    return {"row": number, "name": name.strip(), "family": canonical(name),
            "reps": _integer(reps, "reps", optional=True),
            "status": status, "workout_start": start, "workout_end": end,
            "set_index": _integer(set_index, "set index", maximum=100_000)}


def read_hevy(data, zone=None):
    import io
    reader = csv.DictReader(io.StringIO(data.decode("utf-8-sig"), newline=""))
    fields = reader.fieldnames or []
    required = {"title", "start_time", "end_time", "exercise_title", "set_index", "set_type", "reps"}
    if len(fields) != len(set(fields)) or not required <= set(fields):
        raise ValueError("unexpected Hevy CSV header")
    out = []
    for number, row in enumerate(reader, 1):
        if number > MAX_ROWS or None in row or any(v is None for v in row.values()):
            raise ValueError("invalid or oversized CSV")
        if row["set_type"].strip().casefold() not in {"normal", "warmup", "dropset", "failure"}:
            raise ValueError("unrecognized Hevy set type")
        out.append(_row(number, row["exercise_title"], row["reps"], "logged",
                        _timestamp(row["start_time"], zone), _timestamp(row["end_time"], zone),
                        row["set_index"]))
    if not out:
        raise ValueError("empty workout log")
    return out


def read_boostcamp(data, zone=None):
    payload = json.loads(data)
    if (not isinstance(payload, dict)
            or payload.get("format") != "strap-boostcamp-manual-v1"
            or payload.get("provenance") != "owner-transcribed"
            or not isinstance(payload.get("sets"), list)
            or not 0 < len(payload["sets"]) <= MAX_ROWS):
        raise ValueError("expected STRAP owner-transcribed Boostcamp schema")
    out = []
    for number, row in enumerate(payload["sets"], 1):
        if not isinstance(row, dict) or row.get("status") not in {"completed", "planned", "skipped"}:
            raise ValueError("explicit Boostcamp set status required")
        if row["status"] != "completed" and row.get("actual_reps") is not None:
            raise ValueError("plan/skip cannot claim completed repetitions")
        out.append(_row(number, row.get("exercise"), row.get("actual_reps"), row["status"],
                        _timestamp(row.get("workout_start"), zone),
                        _timestamp(row.get("workout_end"), zone), row.get("set_index")))
    return out


def load_log(path, source, tz=None):
    if source not in SOURCES:
        raise ValueError("unsupported log source")
    zone = ZoneInfo(tz) if tz else None
    data = _load(path)
    rows = (read_hevy if source == "hevy-csv" else read_boostcamp)(data, zone)
    return {"source": source, "sha256": _digest(data), "rows": rows}


def inventory(log):
    rows = log["rows"]
    return {"source": log["source"], "rows": len(rows),
            "status": dict(Counter(r["status"] for r in rows)),
            "exerciseFamilies": dict(Counter(r["family"] or "@unknown" for r in rows)),
            "nativeTargetRows": sum(r["family"] in NATIVE_LABELS for r in rows),
            "logOnlyRows": len(rows), "nativeTrainingAnnotationsCreated": 0,
            "productionEligible": False}


def validate_native(manifest):
    if (not isinstance(manifest, dict)
            or manifest.get("format") != "strap-mg-labelled-strength-v1"
            or manifest.get("clock") != "first_live_r21_header_relative_ms"
            or manifest.get("annotation_source") != "independent"
            or manifest.get("rep_event_kind") != "completion"
            or manifest.get("consent_confirmed") is not True):
        raise ValueError("independent, consented native manifest required")
    targets = manifest.get("targets")
    if (not isinstance(targets, list) or len(targets) < 2
            or len(set(targets)) != len(targets) or not set(targets) <= NATIVE_LABELS):
        raise ValueError("native target census")
    captures = manifest.get("captures")
    if not isinstance(captures, list) or not captures:
        raise ValueError("missing native captures")
    people, hashes, paths = {}, set(), set()
    for cap in captures:
        p, split, path, sha = (cap.get(k) for k in ("participant", "split", "capture", "sha256"))
        if (not isinstance(p, str) or not p.strip() or split not in {"training", "calibration", "test"}
                or not isinstance(path, str) or not path.lower().endswith(".jsonl")
                or not isinstance(sha, str) or not re.fullmatch(r"[a-f0-9]{64}", sha)
                or sha in hashes or path in paths):
            raise ValueError("invalid or reused capture identity")
        if p in people and people[p] != split:
            raise ValueError("participant leakage")
        people[p] = split
        hashes.add(sha)
        paths.add(path)
        annotations = cap.get("annotations")
        if not isinstance(annotations, list):
            raise ValueError("missing annotations")
        last = 0
        for a in annotations:
            start = _integer(a.get("start_ms"), "annotation start", maximum=86_400_000)
            end = _integer(a.get("end_ms"), "annotation end", maximum=86_400_000)
            if (type(a.get("start_ms")) is not int or type(a.get("end_ms")) is not int
                    or start < last or end <= start or a.get("label") not in set(targets) | NEGATIVE):
                raise ValueError("invalid annotation interval")
            if a["label"] in targets:
                reps = _integer(a.get("reps"), "observed reps", minimum=1)
                if type(a.get("reps")) is not int:
                    raise ValueError("observed reps must be integer")
                if "rep_events_ms" in a:
                    ev = a["rep_events_ms"]
                    if (not isinstance(ev, list) or len(ev) != reps
                            or any(type(t) is not int or not start <= t < end for t in ev)
                            or any(b <= a for a, b in zip(ev, ev[1:]))):
                        raise ValueError("invalid independent rep markers")
            elif "reps" in a or "rep_events_ms" in a:
                raise ValueError("negative interval cannot have reps")
            last = end
    return captures


def audit_links(log, manifest, links, manifest_sha):
    captures = validate_native(manifest)
    if (not isinstance(links, dict)
            or links.get("format") != "strap-workout-log-links-v1"
            or links.get("consent_confirmed") is not True
            or links.get("link_source") != "independent-observer"
            or links.get("log_sha256") != log["sha256"]
            or links.get("manifest_sha256") != manifest_sha
            or not isinstance(links.get("links"), list)):
        raise ValueError("hash-pinned independent links required")
    rows = {r["row"]: r for r in log["rows"]}
    used_rows, used_annotations = set(), set()
    counts = Counter()
    per_class = Counter()
    for link in links["links"]:
        ri, ci, ai = (link.get(k) for k in ("row", "capture_index", "annotation_index"))
        if (type(ri) is not int or ri not in rows or type(ci) is not int
                or not 0 <= ci < len(captures) or type(ai) is not int
                or not 0 <= ai < len(captures[ci]["annotations"])):
            raise ValueError("invalid link index")
        if ri in used_rows or (ci, ai) in used_annotations:
            raise ValueError("reused log row or native annotation")
        used_rows.add(ri)
        used_annotations.add((ci, ai))
        row, annotation = rows[ri], captures[ci]["annotations"][ai]
        if row["status"] not in {"logged", "completed"}:
            reason = "notCompleted"
        elif row["family"] not in NATIVE_LABELS or annotation["label"] not in NATIVE_LABELS:
            reason = "unsupportedOrNegative"
        elif row["family"] != annotation["label"]:
            reason = "labelMismatch"
        elif row["reps"] is None or row["reps"] <= 0:
            reason = "missingLoggedReps"
        elif row["reps"] != annotation["reps"]:
            reason = "repMismatch"
        else:
            reason = "corroborated"
            per_class[row["family"]] += 1
            counts["withIndependentRepEvents"] += int("rep_events_ms" in annotation)
        counts[reason] += 1
    return {"source": log["source"], "linkedRows": len(used_rows),
            "unlinkedRows": len(rows) - len(used_rows), "outcomes": dict(counts),
            "corroboratedByClass": dict(per_class),
            "nativeTrainingAnnotationsCreated": 0, "sensorCoverageVerified": False,
            "productionEligible": False}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("--source", required=True, choices=sorted(SOURCES))
    parser.add_argument("--timezone")
    parser.add_argument("--manifest", type=Path)
    parser.add_argument("--links", type=Path)
    args = parser.parse_args()
    if bool(args.manifest) != bool(args.links):
        parser.error("--manifest and --links must be supplied together")
    log = load_log(args.log, args.source, args.timezone)
    report = {"inventory": inventory(log)}
    if args.manifest:
        raw = _load(args.manifest)
        report["pairing"] = audit_links(log, json.loads(raw), json.loads(_load(args.links)), _digest(raw))
    # Never serialize raw names, timestamps, IDs, paths, weights or samples.
    print(json.dumps(report, indent=2, allow_nan=False))


if __name__ == "__main__":
    main()
