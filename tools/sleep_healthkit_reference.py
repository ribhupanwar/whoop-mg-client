"""Local, provenance-preserving binary sleep reference from STRAP HealthKit imports."""
from collections import Counter
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
import json
import plistlib

IST = timezone(timedelta(hours=5, minutes=30))
BUNDLE = "com.whoop.iphone"
PREF_KEY = "strap.appleHealth.import.samples.v1"
SLEEP_TYPE = "HKCategoryTypeIdentifierSleepAnalysis"
LABELS = {
    "0": "in_bed", "HKCategoryValueSleepAnalysisInBed": "in_bed",
    "1": "asleep", "HKCategoryValueSleepAnalysisAsleep": "asleep",
    "HKCategoryValueSleepAnalysisAsleepUnspecified": "asleep",
    "2": "awake", "HKCategoryValueSleepAnalysisAwake": "awake",
}


@dataclass(frozen=True, order=True)
class Span:
    start: int
    end: int
    label: str


def unix(value):
    """Exact epoch microseconds. Require an explicit offset on strings."""
    if type(value) in (int, float):
        from decimal import Decimal
        micros = Decimal(str(value)) * 1000000
        if not micros.is_finite() or micros != micros.to_integral_value():
            raise ValueError("invalid Unix-second precision")
        return int(micros)
    if not isinstance(value, str):
        raise ValueError("timestamp must be Unix seconds or ISO with offset")
    dt = datetime.fromisoformat(value.replace("Z", "+00:00"))
    if dt.utcoffset() is None:
        raise ValueError("timestamp lacks UTC offset")
    delta = dt.astimezone(timezone.utc) - datetime(1970, 1, 1, tzinfo=timezone.utc)
    return (delta.days * 86400 + delta.seconds) * 1000000 + delta.microseconds


def interval(a, b, label):
    a, b = unix(a), unix(b)
    if b <= a:
        raise ValueError("empty or reversed interval")
    return Span(a, b, label)


def wake_day(end):
    # End is exclusive: exactly midnight must not move a night to the next date.
    return (datetime(1970, 1, 1, tzinfo=timezone.utc) +
            timedelta(microseconds=end - 1)).astimezone(IST).date().isoformat()


def load_reference(path):
    with path.open("rb") as f:
        rows = json.loads(plistlib.load(f)[PREF_KEY])
    if not isinstance(rows, list):
        raise ValueError("HealthKit preference must be a list")
    spans, audit = set(), Counter()
    for row in rows:
        if row.get("sourceBundle") != BUNDLE or row.get("type") != SLEEP_TYPE:
            continue
        vals = row.get("values") or {}
        label = LABELS.get(str(vals.get("categoryValue", row.get("categoryValue"))))
        if label is None:
            audit["unsupported_category"] += 1
            continue
        # A malformed authoritative record is not silently dropped.
        span = interval(row["startUnix"], row["endUnix"], label)
        if span in spans:
            audit["exact_duplicates"] += 1
        spans.add(span)
    for span in spans:
        audit[span.label] += 1
    return tuple(sorted(spans)), dict(sorted(audit.items()))


def timeline(spans, lo, hi):
    """Yield disjoint [start,end) segments. Contradictions stay unscored."""
    changes = {lo: Counter(), hi: Counter()}
    for s in spans:
        a, b = max(lo, s.start), min(hi, s.end)
        if a < b and s.label in ("awake", "asleep"):
            changes.setdefault(a, Counter())[s.label] += 1
            changes.setdefault(b, Counter())[s.label] -= 1
    active = Counter()
    times = sorted(changes)
    for a, b in zip(times, times[1:]):
        active.update(changes[a])
        labels = [k for k in ("awake", "asleep") if active[k] > 0]
        yield Span(a, b, "conflict" if len(labels) == 2 else labels[0] if labels else "unknown")
