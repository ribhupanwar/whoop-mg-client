"""Offline prespecified sleep-end sensitivity candidates. No app call sites.

Inputs use the archive's coarse state codes, not EEG stage labels. Both
variants preserve onset and require a later independently corroborated wake.
The quiet-up variant is an exploratory counterfactual, not a sleep assertion.
"""
from __future__ import annotations

from dataclasses import dataclass
from math import isfinite
from statistics import median


WINDOW = 60
BASELINE_MINUTES = 5
LOOK_AHEAD_MINUTES = 18
MIN_WORN = 54
MAX_GAP = 8


@dataclass(frozen=True)
class WakeRow:
    unix: int
    hr: int | None
    motion: float | None
    rr_present: bool
    band_state: int | None
    worn: bool


@dataclass(frozen=True)
class WakeShadowResult:
    end_exclusive: int
    reason: str
    quiet_minutes: int = 0
    explicit_sleep_minutes: int = 0


def _valid(row):
    return (row.worn and row.hr is not None and 35 <= row.hr <= 220
            and row.motion is not None and isfinite(row.motion) and row.motion >= 0)


def _dense(rows, start, width):
    secs = [r.unix for r in rows]
    if len(secs) < (width * MIN_WORN // WINDOW):
        return False
    points = [start-1, *secs, start+width]
    return max(b-a-1 for a,b in zip(points,points[1:])) <= MAX_GAP


def evaluate_end(rows, start, end, *, allow_quiet_up=False):
    """Evaluate a retrospective end proposal using half-open seconds.

    Only examine a flagged terminal transition. Missing or contradictory
    evidence, a long episode, or no observed final wake leaves the end alone.
    Never include the two-minute confirmation interval in sleep time.
    """
    if type(start) is not int or type(end) is not int or end <= start:
        raise ValueError("invalid baseline interval")
    lo = max(start, end - BASELINE_MINUTES * WINDOW)
    hi = end + LOOK_AHEAD_MINUTES * WINDOW
    relevant = sorted((r for r in rows if lo <= r.unix < hi), key=lambda r:r.unix)
    if len({r.unix for r in relevant}) != len(relevant):
        return WakeShadowResult(end, "duplicate_seconds")
    by_time = {r.unix:r for r in relevant}
    pre, post = by_time.get(end-1), by_time.get(end)
    if not (pre and post and _valid(pre) and _valid(post) and
            pre.band_state == 2 and post.band_state == 3):
        return WakeShadowResult(end,"no_exact_terminal_transition")
    baseline = [r for r in relevant if end-300 <= r.unix < end and _valid(r)]
    if not _dense(baseline,end-300,300):
        return WakeShadowResult(end,"insufficient_presleep_baseline")
    quiet_baseline = [r for r in baseline if r.band_state == 2 and r.motion <= .015]
    if len(quiet_baseline) < 180:
        return WakeShadowResult(end,"insufficient_quiet_baseline")
    hr0 = median(r.hr for r in quiet_baseline)
    mad = median(abs(r.hr-hr0) for r in quiet_baseline)
    rise = max(8, 3*mad)
    quiet_minutes = explicit = active_run = unknown_run = 0
    quiet_run = declared_run = best_quiet = best_declared = 0
    for from_unix in range(end,hi,WINDOW):
        minute = [by_time[u] for u in range(from_unix,from_unix+WINDOW)
                  if u in by_time and _valid(by_time[u])]
        if not _dense(minute,from_unix,WINDOW):
            return WakeShadowResult(end,"missing_tail",quiet_minutes,explicit)
        low_motion = sum(r.motion <= .015 for r in minute)
        strong_motion = sum(r.motion >= .03 for r in minute)
        rr = sum(r.rr_present for r in minute)
        hr = median(r.hr for r in minute)
        # These independent signals must agree for two adjacent minutes;
        # state 3 is supporting context, never an adequate wake test alone.
        active = (strong_motion >= 12 and hr >= hr0+rise
                  and sum(r.band_state in (0,3) for r in minute) >= 45)
        supported_quiet = low_motion >= 48 and hr <= hr0+max(3,mad) and rr >= 24
        rec = supported_quiet and sum(r.band_state == 2 for r in minute) >= 48
        if active:
            quiet_run = declared_run = 0
            active_run += 1
            unknown_run = 0
            if active_run == 2:
                wake = from_unix-WINDOW
                if best_quiet < 3:
                    return WakeShadowResult(end,"early_sustained_wake",quiet_minutes,explicit)
                if best_declared < 2 and not allow_quiet_up:
                    return WakeShadowResult(end,"no_positive_resumption",quiet_minutes,explicit)
                return WakeShadowResult(wake,
                    "positive_resumption" if best_declared >= 2 else "quiet_up_counterfactual",
                    quiet_minutes,explicit)
        else:
            active_run = 0
            if supported_quiet:
                if sum(r.band_state in (2,3) for r in minute) < 48:
                    return WakeShadowResult(end,"ambiguous_state",quiet_minutes,explicit)
                quiet_minutes += 1
                explicit += int(rec)
                quiet_run += 1
                declared_run = declared_run+1 if rec else 0
                best_quiet = max(best_quiet,quiet_run)
                best_declared = max(best_declared,declared_run)
                unknown_run = 0
            else:
                quiet_run = declared_run = 0
                unknown_run += 1
                if from_unix > end and unknown_run >= 2:
                    return WakeShadowResult(end,"ambiguous_tail",quiet_minutes,explicit)
    return WakeShadowResult(end,"no_confirmed_later_wake",quiet_minutes,explicit)


def stage_support(rows, segments):
    """Summarize evidence *under* existing predictions, without relabeling.

    Supply non-overlapping (start, end_exclusive, label) tuples. Absent
    observations, HR-only rows and unusable motion are not evidence-equivalent.
    Gaps never create stage transitions.
    """
    valid_labels = {"wake", "light", "deep", "rem"}
    bounds = sorted(segments)
    prior = None
    output = {k: {q: 0 for q in ("nominal_seconds","observed_seconds",
                                  "usable_hr_motion_seconds","rr_supported_seconds")} for k in valid_labels}
    by_time = {}
    for row in rows:
        if row.unix in by_time:
            raise ValueError("duplicate seconds in evidence")
        by_time[row.unix] = row
    transitions = 0
    for start, end, label in bounds:
        if label not in valid_labels or start >= end or end-start > 24*3600 or (prior and start < prior[1]):
            raise ValueError("invalid or overlapping stage segments")
        transitions += int(bool(prior and start == prior[1] and label != prior[2]))
        prior = start, end, label
        counts = output[label]
        counts["nominal_seconds"] += end-start
        for timestamp in range(start,end):
            row = by_time.get(timestamp)
            if row is None:
                continue
            counts["observed_seconds"] += 1
            if _valid(row):
                counts["usable_hr_motion_seconds"] += 1
                counts["rr_supported_seconds"] += int(row.rr_present)
    return {"stage_evidence": output, "contiguous_stage_transitions": transitions}
