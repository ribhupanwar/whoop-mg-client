"""Offline episode metrics for fixed-duration, annotation-independent windows.

An unlabelled/mixed truth (None) is not observed rest. Predictions may
continue through it; ground-truth runs and boundary scoring may not.
"""

from collections import Counter, defaultdict
from statistics import median

LABELS = ("cycling", "elliptical", "rowing")
UNKNOWN = "unknown"
WINDOW_SECONDS = 5


def _runs(rows, label, column):
    runs = []
    for i, row in enumerate(rows):
        if row[column] != label:
            continue
        if runs and row[0] and runs[-1][1] == i:
            runs[-1] = (runs[-1][0], i + 1)
        else:
            runs.append((i, i + 1))
    return runs


def _boundary_observed(rows, edge):
    return (0 < edge < len(rows) and rows[edge][0]
            and rows[edge - 1][1] is not None and rows[edge][1] is not None)


def _offset_summary(offsets):
    return {"count": len(offsets),
            "median_signed_seconds": median(offsets) if offsets else None,
            "median_absolute_seconds": median(map(abs, offsets)) if offsets else None}


def score_episode_streams(streams, *, window_seconds=WINDOW_SECONDS, labels=LABELS):
    """Score independent streams of (joins_previous, truth, prediction).

    Truth is a target, 'unknown' (labelled non-target), or None (unscored).
    Prediction is a target or 'unknown'. Fixed-duration window edges are
    proxies, not sample-precise workout boundaries. No threshold is fitted.
    """
    if type(window_seconds) is not int or window_seconds <= 0:
        raise ValueError("window_seconds must be a positive integer")
    labels = tuple(labels)
    if not labels or len(set(labels)) != len(labels) or any(
            not isinstance(label, str) or not label or label == UNKNOWN for label in labels):
        raise ValueError("invalid target labels")
    fields = ("truth_runs", "detected_truth_runs", "fragmented_truth_runs",
              "predicted_runs", "matched_predicted_runs", "merged_predicted_runs",
              "wrong_only_predicted_runs", "unmatched_mixed_predicted_runs",
              "unscored_only_predicted_runs", "correct_predicted_windows",
              "wrong_predicted_windows", "unscored_predicted_windows")
    counts = {label: Counter(dict.fromkeys(fields, 0)) for label in labels}
    starts = defaultdict(list)
    ends = defaultdict(list)
    for stream in streams:
        rows = list(stream)
        for i, (joins, truth, prediction) in enumerate(rows):
            if not isinstance(joins, bool) or (i == 0 and joins):
                raise ValueError("invalid stream continuity")
            if truth not in (*labels, UNKNOWN, None) or prediction not in (*labels, UNKNOWN):
                raise ValueError("invalid activity label")
        for label in labels:
            c = counts[label]
            truth_runs = _runs(rows, label, 1)
            predicted_runs = _runs(rows, label, 2)
            c["truth_runs"] += len(truth_runs)
            c["predicted_runs"] += len(predicted_runs)
            truth_at = {i: t for t, (a, b) in enumerate(truth_runs) for i in range(a, b)}
            truth_hits = defaultdict(set)
            prediction_hits = []
            for p, (a, b) in enumerate(predicted_runs):
                hits = {truth_at[i] for i in range(a, b) if i in truth_at}
                prediction_hits.append(hits)
                for t in hits:
                    truth_hits[t].add(p)
                correct = sum(rows[i][1] == label for i in range(a, b))
                unscored = sum(rows[i][1] is None for i in range(a, b))
                wrong = b - a - correct - unscored
                c["correct_predicted_windows"] += correct
                c["wrong_predicted_windows"] += wrong
                c["unscored_predicted_windows"] += unscored
                if hits:
                    c["matched_predicted_runs"] += 1
                    c["merged_predicted_runs"] += len(hits) > 1
                elif wrong and not unscored:
                    c["wrong_only_predicted_runs"] += 1
                elif wrong:
                    c["unmatched_mixed_predicted_runs"] += 1
                else:
                    c["unscored_only_predicted_runs"] += 1
            c["detected_truth_runs"] += len(truth_hits)
            c["fragmented_truth_runs"] += sum(len(hits) > 1 for hits in truth_hits.values())
            for t, hits in truth_hits.items():
                # Do not manufacture an edge error by arbitrarily choosing a
                # fragment or assigning one prediction to multiple true runs.
                if len(hits) != 1:
                    continue
                p = next(iter(hits))
                if len(prediction_hits[p]) != 1:
                    continue
                ta, tb = truth_runs[t]
                pa, pb = predicted_runs[p]
                if any(rows[i][1] is None for i in range(min(ta, pa), max(tb, pb))):
                    continue
                if _boundary_observed(rows, ta) and _boundary_observed(rows, pa):
                    starts[label].append((pa - ta) * window_seconds)
                if _boundary_observed(rows, tb) and _boundary_observed(rows, pb):
                    ends[label].append((pb - tb) * window_seconds)
    return {label: {**counts[label], "start_error": _offset_summary(starts[label]),
                    "end_error": _offset_summary(ends[label])} for label in labels}
