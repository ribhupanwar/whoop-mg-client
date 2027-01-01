"""Compare two local snapshots of NewWorkoutDTO fields for the same account.

Input files must be chronological JSON arrays of normalized records. Do not
supply a public v2 workout export, raw band history or flattened Workout values.
Print counts only. No service calls, sport predictions or production effects.
"""
import argparse
from collections import Counter
import json


def integer(n):
    return type(n) is int and -(1 << 63) <= n < (1 << 63)


def observation(row):
    """Preserve raw optionality. Never infer a sport from the outer zero."""
    if not isinstance(row, dict):
        raise ValueError("Expected a normalized NewWorkoutDTO record")
    allowed = {"activityId", "sportId", "source", "autoDetected"}
    if not row or row.keys() - allowed:
        raise ValueError("Provide only the normalized cycle fields")
    key, sport = row.get("activityId"), row.get("sportId")
    if key is not None and (type(key) is not int or not 0 <= key < 1 << 64):
        raise ValueError("Expected optional UInt activityId")
    if sport is not None and not integer(sport):
        raise ValueError("Expected optional Int sportId")
    marker, source = row.get("autoDetected"), row.get("source")
    if marker is not None and type(marker) is not bool:
        raise ValueError("Expected optional Bool autoDetected")
    if source is not None and not isinstance(source, str):
        raise ValueError("Expected optional String source")
    return key, (sport, source, marker)


def index(rows):
    if not isinstance(rows, list):
        raise ValueError("Expected a list of normalized records")
    lookup = {}
    unresolved = 0
    for row in rows:
        key, fields = observation(row)
        if not key:
            unresolved += 1
        elif key in lookup:
            raise ValueError("Duplicate activityId in one snapshot")
        else:
            lookup[key] = fields
    return lookup, unresolved


def compare(before, after):
    a, missing_a = index(before)
    b, missing_b = index(after)
    ids = a.keys() & b.keys()
    changes = Counter()
    for key in ids:
        old, source, marker = a[key]
        new, new_source, new_marker = b[key]
        if old == new:
            continue
        if old is None or new is None:
            changes["optional_presence_changed"] += 1
        elif old != -1 or new < 0:
            changes["other_id_change"] += 1
        elif marker is True and new_marker is True and source == new_source == "auto":
            changes["generic_to_nonnegative_same_auto_markers"] += 1
        else:
            changes["generic_to_nonnegative_other_or_unknown_markers"] += 1
    return {"matched": len(ids), "before_only": len(a) - len(ids),
            "after_only": len(b) - len(ids), "unusable_before": missing_a,
            "unusable_after": missing_b, "changes": dict(changes),
            "classifier_origin_proven": False}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before")
    parser.add_argument("after")
    args = parser.parse_args()
    with open(args.before, encoding="utf-8") as first, open(args.after, encoding="utf-8") as last:
        print(json.dumps(compare(json.load(first), json.load(last)), sort_keys=True, indent=2))
