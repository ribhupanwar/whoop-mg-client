"""Offline WHOOP MG cardio qualification and subject-disjoint research replay."""

import argparse
from bisect import bisect_right
from collections import Counter
from hashlib import sha256
import json
import os
from pathlib import Path
import struct

from tools.activity_dsads_cardio_confusions import LABELS, STEPPER, UNKNOWN, Window
from tools.activity_temporal_elliptical import TimedWindow, report, score_timelines
from tools.benchmark_activity_mg_capture import reassemble
from tools.research.wad_raw_overlap_v51 import qualify
from whoop.accuracy.activity_hybrid import R21_HYBRID_DOMAIN, qualified_r21_features

FORMAT = "strap-mg-labelled-cardio-v1"
CLOCK = "first_live_r21_header_relative_ms"
Q15 = 32768
WINDOW_SECONDS = 10
ACTIVITIES = {"rest": 1, "other": 2, "stepper": STEPPER, "elliptical": 14, "cycling": 15, "rowing": 17}
REQUIREMENTS = {
    "training": {label: 5 for label in (*LABELS, "stepper")},
    "calibration": {**dict.fromkeys(LABELS, 3), "stepper": 1, "rest": 1},
    "test": dict.fromkeys((*LABELS, "stepper", "rest"), 1),
}


def validate_manifest(document):
    if not isinstance(document, dict) or any(document.get(key) != value for key, value in (
        ("format", FORMAT), ("clock", CLOCK), ("annotation_source", "independent"),
    )):
        raise ValueError("expected independent annotations with the supported MG capture clock")
    captures = document.get("captures")
    if not isinstance(captures, list) or not captures:
        raise ValueError("manifest must include at least one capture")
    subjects = {}
    for entry in captures:
        if not isinstance(entry, dict):
            raise ValueError("invalid capture entry")
        subject, split, path = (entry.get(key) for key in ("participant", "split", "capture"))
        if (not isinstance(subject, str) or not subject or subject != subject.strip()
                or not isinstance(split, str) or split not in REQUIREMENTS
                or not isinstance(path, str) or not path.strip()):
            raise ValueError("invalid participant, split or capture location")
        if subjects.setdefault(subject, split) != split:
            raise ValueError("participant appears in more than one split")
        annotations = entry.get("annotations")
        if not isinstance(annotations, list):
            raise ValueError("expected an ordered annotation array")
        previous_end = 0
        for interval in annotations:
            if not isinstance(interval, dict):
                raise ValueError("invalid annotation interval")
            start, end, label = (interval.get(key) for key in ("start_ms", "end_ms", "label"))
            if (type(start) is not int or type(end) is not int
                    or not previous_end <= start < end or not isinstance(label, str) or label not in ACTIVITIES):
                raise ValueError("invalid, unordered or overlapping annotation interval")
            previous_end = end
    return captures


def capture_records(handle):
    for line in handle:
        if line.strip():
            row = json.loads(line)
            if not isinstance(row, dict) or row.get("type") == "marker" or "marker" in row:
                raise ValueError("split capture at recording markers before replay")
            yield row


def qualified_windows(blocks):
    """Yield start/end Q15 ticks, continuity and features from verified live R21."""
    previous = last_window_end = None
    pending = []
    last_bytes = None
    for block in blocks:
        if len(block) != 1232:
            raise ValueError("unexpected live R21 frame length")
        _, unix, sub = struct.unpack_from("<IIH", block, 3)
        tick = unix * Q15 + sub
        if sub >= Q15:
            pending.clear()
            last_window_end = None
            continue
        if tick == previous and block == last_bytes:
            continue
        if previous is not None and tick <= previous:
            pending.clear()
            last_window_end = None
            continue
        if previous is None or tick != previous + Q15:
            pending.clear()
            last_window_end = None
        previous, last_bytes = tick, block
        if not qualify(block):
            pending.clear()
            last_window_end = None
            continue
        pending.append(block)
        if len(pending) == WINDOW_SECONDS:
            features = qualified_r21_features(pending)
            pending.clear()
            start, end = tick - (WINDOW_SECONDS - 1) * Q15, tick + Q15
            if features is None:
                last_window_end = None
                continue
            yield start, end, start == last_window_end, features
            last_window_end = end


def annotate_windows(blocks, annotations, subject, *, export_rows=None):
    if not blocks:
        return []
    first_header = next(((unix, sub) for _, unix, sub in
                         (struct.unpack_from("<IIH", block, 3) for block in blocks)
                         if sub < Q15), None)
    if first_header is None:
        return []
    origin = first_header[0] * Q15 + first_header[1]
    starts = [row["start_ms"] * Q15 for row in annotations]
    ends = [row["end_ms"] * Q15 for row in annotations]
    timeline = []
    for start, end, continuous, features in qualified_windows(blocks):
        start_ms_scaled = (start - origin) * 1000
        index = bisect_right(starts, start_ms_scaled) - 1
        label = annotations[index]["label"] if index >= 0 and (end - origin) * 1000 <= ends[index] else None
        row = Window(subject, ACTIVITIES.get(label, 0), features, label if label in LABELS else UNKNOWN)
        timeline.append(TimedWindow(row, continuous))
        if export_rows is not None:
            export_rows.append({
                "start_q15": start - origin, "end_q15": end - origin,
                "joins_previous": continuous, "label": label, "vector": features,
            })
    return timeline


def read_cohort(entries, directory, *, export_sessions=None):
    paths, seen_blocks = set(), set()
    timelines = {split: {} for split in REQUIREMENTS}
    subjects = {split: set() for split in REQUIREMENTS}
    participant_ids = {}
    for session, entry in enumerate(entries):
        path = (directory / entry["capture"]).resolve()
        if path in paths:
            raise ValueError("capture file appears more than once")
        paths.add(path)
        try:
            with path.open(encoding="utf-8") as handle:
                blocks = [data for _, data in reassemble(capture_records(handle)) if data[:2] == b"\x2b\x15"]
        except OSError as error:
            raise ValueError(f"cannot read capture entry {session + 1}") from error
        if any(len(block) != 1232 for block in blocks):
            raise ValueError("unexpected live R21 frame length")
        digests = {sha256(block).digest() for block in blocks}
        if digests & seen_blocks:
            raise ValueError("live R21 frames appear in more than one capture")
        seen_blocks.update(digests)
        person = participant_ids.setdefault(entry["participant"], len(participant_ids))
        split = entry["split"]
        subjects[split].add(person)
        output = [] if export_sessions is not None else None
        timelines[split][session] = annotate_windows(blocks, entry["annotations"], person, export_rows=output)
        if export_sessions is not None:
            export_sessions.append({"participant": person, "session": session, "split": split,
                                    "windows": output})
    return timelines, subjects


def qualification(timelines, subjects):
    names = {value: label for label, value in ACTIVITIES.items()}
    result = {}
    for split, sessions in timelines.items():
        counts = Counter(names.get(row.motion.activity, "unscored") for rows in sessions.values() for row in rows)
        minimums = REQUIREMENTS[split]
        result[split] = {
            "participants": len(subjects[split]),
            "captures": len(sessions),
            "captures_with_complete_windows": sum(bool(rows) for rows in sessions.values()),
            "windows": dict(counts),
            "missing_windows": {label: minimum - counts[label] for label, minimum in minimums.items()
                                if counts[label] < minimum},
        }
    return result


def evaluate(document, directory, *, qualify_only=False, export_sessions=None):
    if export_sessions is not None and not qualify_only:
        raise ValueError("private window export requires qualification-only mode")
    timelines, subjects = read_cohort(validate_manifest(document), directory, export_sessions=export_sessions)
    summary = qualification(timelines, subjects)
    sufficient = all(split["participants"] and not split["missing_windows"] for split in summary.values())
    output = {"domain": R21_HYBRID_DOMAIN, "window_seconds": WINDOW_SECONDS,
              "research_replay_ready": sufficient, "coverage": summary}
    if qualify_only or not sufficient:
        return output
    training, calibration = (
        [row.motion for rows in timelines[split].values() for row in rows if row.motion.activity]
        for split in ("training", "calibration")
    )
    test = timelines["test"]
    decisions, _ = score_timelines(training, calibration, test)
    result = report(test, decisions, elliptical_activity=14, cycling_activities=(15,), window_seconds=WINDOW_SECONDS)
    for policy in result["pooled"].values():
        policy["confusion"] = {
            label: policy["confusion"][f"a{activity:02d}"]
            for label, activity in ACTIVITIES.items() if f"a{activity:02d}" in policy["confusion"]
        }
    output["test"] = {
        "pooled": result["pooled"],
        "complete_windows": result["complete_windows"],
        "unscored_windows": result["mixed_or_unlabelled_windows"],
        "rescue_vs_confirmed": result["rescue_vs_confirmed"],
    }
    return output


def write_private_windows(path, sessions):
    bundle = {"format": "strap-mg-canonical-windows-v1", "domain": R21_HYBRID_DOMAIN,
              "clock": CLOCK, "ticks_per_second": Q15, "window_seconds": WINDOW_SECONDS,
              "sessions": sessions}
    data = json.dumps(bundle, separators=(",", ":"), allow_nan=False)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as output:
        output.write(data)
        output.write("\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--qualify-only", action="store_true")
    parser.add_argument("--private-windows", type=Path,
                        help="Export canonical labelled replay windows locally; never publish this file")
    args = parser.parse_args()
    try:
        document = json.loads(args.manifest.read_text(encoding="utf-8"))
        sessions = [] if args.private_windows is not None else None
        result = evaluate(document, args.manifest.parent,
                          qualify_only=args.qualify_only or sessions is not None, export_sessions=sessions)
        if sessions is not None:
            write_private_windows(args.private_windows, sessions)
    except OSError:
        parser.exit(2, "Could not open the private manifest or capture.\n")
    except (AttributeError, KeyError, TypeError, OverflowError, struct.error, json.JSONDecodeError):
        parser.exit(2, "Malformed manifest or capture data.\n")
    except ValueError as error:
        parser.exit(2, f"{error}\n")
    print(json.dumps(result, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
