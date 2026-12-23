"""Python parity twin of Swift `AppleHealthStepHistory`.

Aggregates imported Apple Health `HKQuantityTypeIdentifierStepCount` records
into compact daily totals with interval-overlap-aware source precedence so
overlapping Apple Watch, iPhone, and third-party (e.g. WHOOP app) step writes
are never double-counted. Never adds onto an existing band-recorded total.
"""

from __future__ import annotations

import math
from collections import defaultdict
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Any, Sequence
from zoneinfo import ZoneInfo

STEP_COUNT_IDENTIFIER = "HKQuantityTypeIdentifierStepCount"
MAX_SINGLE_SAMPLE_STEPS = 50_000.0
DEFAULT_MAX_DAYS = 366


@dataclass(frozen=True)
class DailyBackfilledSteps:
    date_key: str
    steps: int
    source_count: int
    sample_count: int
    skipped_overlaps: int
    provenance: str = "apple_health_deduplicated"
    has_estimated_partial_overlap: bool = False


def _day_key(unix_s: float, tz_name: str | None, default_tz: Any) -> str:
    tz = default_tz
    if tz_name:
        try:
            tz = ZoneInfo(tz_name)
        except Exception:
            tz = default_tz
    return datetime.fromtimestamp(unix_s, tz=tz).strftime("%Y-%m-%d")


def aggregate_daily_steps(
    records: Sequence[dict[str, Any]],
    *,
    default_tz: Any = timezone.utc,
    max_days: int = DEFAULT_MAX_DAYS,
    policy: str = "strict_skip_overlap",
) -> dict[str, DailyBackfilledSteps]:
    """Deterministic daily step aggregator matching Swift `AppleHealthStepHistory`.

    `policy="strict_skip_overlap"` (default) avoids assuming uniform step rate
    inside overlapping intervals. `policy="proportional_uncovered"` opts into
    linear uncovered-fraction credit and sets `has_estimated_partial_overlap=True`.
    """
    if policy not in ("strict_skip_overlap", "proportional_uncovered"):
        raise ValueError(f"Unsupported overlap policy: {policy!r}")
    by_day_source: dict[str, dict[str, list[tuple[float, float, float]]]] = defaultdict(
        lambda: defaultdict(list)
    )
    for row in records:
        if row.get("type") != STEP_COUNT_IDENTIFIER:
            continue
        t0 = row.get("startUnix")
        t1 = row.get("endUnix")
        vals = row.get("values") or {}
        val = vals.get("value")
        if (
            not isinstance(t0, (int, float))
            or not isinstance(t1, (int, float))
            or not isinstance(val, (int, float))
        ):
            continue
        if not (math.isfinite(t0) and math.isfinite(t1) and t1 >= t0):
            continue
        if not (math.isfinite(val) and 0.0 < val <= MAX_SINGLE_SAMPLE_STEPS):
            continue
        day_key = _day_key(float(t0), row.get("timezone"), default_tz)
        src = str(row.get("sourceBundle") or "")
        by_day_source[day_key][src].append((float(t0), float(t1), float(val)))

    output: dict[str, DailyBackfilledSteps] = {}
    for day_key in sorted(by_day_source.keys())[-max(1, max_days) :]:
        source_map = by_day_source[day_key]
        has_first_party = any(s.startswith("com.apple.health.") for s in source_map)
        eligible = (
            {s: v for s, v in source_map.items() if s.startswith("com.apple.health.")}
            if has_first_party
            else source_map
        )
        ordered_sources = sorted(
            eligible.items(),
            key=lambda kv: (-sum(x[2] for x in kv[1]), kv[0]),
        )

        accepted_intervals: list[tuple[float, float]] = []
        accepted_total = 0.0
        sample_count = 0
        skipped_overlaps = 0
        contributing_sources = 0

        used_proportional = False
        for _, raw_intervals in ordered_sources:
            sorted_iv = sorted(raw_intervals, key=lambda x: (x[0], x[1]))
            added_from_source = 0
            new_accepted: list[tuple[float, float]] = []
            for start, end, val in sorted_iv:
                duration = end - start
                if duration <= 0.0:
                    if any(start == ea and end == eb for ea, eb in accepted_intervals):
                        skipped_overlaps += 1
                        continue
                    new_accepted.append((start, end))
                    accepted_total += val
                    sample_count += 1
                    added_from_source += 1
                    continue

                if policy == "strict_skip_overlap":
                    overlaps = any(
                        (start <= ea <= end) if ea == eb else (start < eb and end > ea)
                        for ea, eb in accepted_intervals
                    )
                    if overlaps:
                        skipped_overlaps += 1
                        continue
                    new_accepted.append((start, end))
                    accepted_total += val
                    sample_count += 1
                    added_from_source += 1
                else:
                    uncovered = _subtract_intervals(start, end, accepted_intervals)
                    uncovered_len = sum(b - a for a, b in uncovered)
                    if uncovered_len <= 1e-6:
                        skipped_overlaps += 1
                        continue
                    if uncovered_len < duration - 1e-6:
                        skipped_overlaps += 1
                        used_proportional = True
                    new_accepted.extend(uncovered)
                    accepted_total += val * (uncovered_len / duration)
                    sample_count += 1
                    added_from_source += 1
            if added_from_source > 0:
                contributing_sources += 1
                accepted_intervals.extend(new_accepted)

        if sample_count > 0:
            output[day_key] = DailyBackfilledSteps(
                date_key=day_key,
                steps=int(round(accepted_total)),
                source_count=contributing_sources,
                sample_count=sample_count,
                skipped_overlaps=skipped_overlaps,
                provenance="apple_health_deduplicated_partial_est" if used_proportional else "apple_health_deduplicated",
                has_estimated_partial_overlap=used_proportional,
            )
    return output


def _subtract_intervals(
    start: float, end: float, covered: Sequence[tuple[float, float]]
) -> list[tuple[float, float]]:
    """Return disjoint sub-intervals of [start, end) not covered by `covered`."""
    if end <= start:
        return []
    hits = sorted(
        (max(start, ea), min(end, eb))
        for ea, eb in covered
        if min(end, eb) > max(start, ea)
    )
    if not hits:
        return [(start, end)]
    out: list[tuple[float, float]] = []
    cursor = start
    for lo, hi in hits:
        if lo > cursor + 1e-6:
            out.append((cursor, lo))
        if hi > cursor:
            cursor = hi
    if end > cursor + 1e-6:
        out.append((cursor, end))
    return out


def resolve_effective_steps(
    band_steps: int | None,
    backfilled: int | None,
    *,
    band_coverage: str = "unknown",
    allow_partial_band_replacement: bool = True,
) -> tuple[int | None, str]:
    """Resolve daily steps honestly without double-counting band and Apple Health."""
    if isinstance(band_steps, int) and band_steps >= 0:
        if band_coverage == "partial" and allow_partial_band_replacement and isinstance(backfilled, int) and backfilled > band_steps:
            return backfilled, "apple_health_replaces_partial_band"
        return band_steps, ("band_partial" if band_coverage == "partial" else "band")
    if isinstance(backfilled, int) and backfilled >= 0:
        return backfilled, "apple_health_deduplicated"
    return None, "unavailable"


def merge_backfill_steps(
    band_steps_by_day: dict[str, int | None],
    backfilled: dict[str, DailyBackfilledSteps],
) -> dict[str, int]:
    """Return merged daily steps, never adding Apple Health onto band totals."""
    merged: dict[str, int] = {
        k: v for k, v in band_steps_by_day.items() if isinstance(v, int) and v >= 0
    }
    for day_key, rec in backfilled.items():
        if day_key not in merged:
            merged[day_key] = rec.steps
    return merged
