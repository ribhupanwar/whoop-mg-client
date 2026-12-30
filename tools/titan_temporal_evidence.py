"""Research-only paired fixed-clock MHEALTH evaluation.

Reuse the existing nominal 50 Hz stream parser. Scoring labels never affect
inference or EMA state. Subject boundaries and invalid sensor windows reset
the EMA; mixed/unlabelled windows with usable sensors remain inference context.
No live model, activity persistence, or threshold fitting.
"""
from collections import Counter
import math

from tools.activity_episode_metrics import UNKNOWN, score_episode_streams
from tools.benchmark_activity_mhealth_stream import HZ, LABELS as MHEALTH_FAMILIES, WIDTH, fixed_stream
from whoop.titan_neural_shadow import aggregate_temporal_probabilities, classification_summary

ABSTAIN = "abstain"
UNKNOWN_TRUTH = "unknown_jump"


def _truth_windows(windows, episodes, known_labels):
    """One named family must cover the entire nominal window to score it."""
    i = 0
    for start, end, _ in windows:
        while i < len(episodes) and episodes[i].end <= start:
            i += 1
        if i < len(episodes):
            episode = episodes[i]
            if episode.start <= start and end <= episode.end:
                if episode.label in known_labels:
                    yield episode.label
                    continue
                if episode.label in MHEALTH_FAMILIES and episode.label != "unlabelled":
                    # A named but untrained family is explicit open-set
                    # evidence, not a missing annotation.
                    yield UNKNOWN_TRUTH
                    continue
        yield None


def _label(probs, labels, threshold):
    return labels[max(range(len(labels)), key=probs.__getitem__)] if max(probs) >= threshold else ABSTAIN


def fixed_clock_evaluation(subject_streams, labels, predictors, *,
                           probability_predictor=None, threshold=None):
    """Evaluate paired predictors on identical full windows; return aggregates.

    Predictors receive only six downsampled right-wrist axes. Optional CNN
    probabilities use the already-calibrated threshold, never TEST labels.
    Annotated invalid sensor windows count as abstentions in classification,
    but censor episode boundaries. Unscored windows are never called rest.
    """
    labels = tuple(labels)
    if not labels or len(set(labels)) != len(labels) or {ABSTAIN, UNKNOWN_TRUTH, UNKNOWN} & set(labels):
        raise ValueError("invalid known labels")
    if not predictors and probability_predictor is None:
        raise ValueError("no predictors")
    names = list(predictors)
    cnn_names = ()
    if probability_predictor is not None:
        if (threshold is None or not math.isfinite(threshold) or not 0 <= threshold <= 1
                or {"cnn", "cnn_ema"} & set(names)):
            raise ValueError("invalid calibrated CNN evaluation settings")
        cnn_names = ("cnn", "cnn_ema")
        names.extend(cnn_names)
    subjects = set()
    totals = {name: ([], []) for name in names}
    streams = {name: [] for name in names}
    by_subject = {}
    for subject, lines in subject_streams:
        if subject in subjects:
            raise ValueError("duplicate evaluation subject")
        subjects.add(subject)
        windows, annotations = fixed_stream(lines, lambda axes: axes)
        truths = list(_truth_windows(windows, annotations, labels))
        predictions = {name: [ABSTAIN] * len(windows) for name in names}
        sensor_valid = [axes is not None and all(math.isfinite(v) for a in axes for v in a)
                        for _, _, axes in windows]
        cnn_valid = list(sensor_valid)
        pending_probs, pending_indexes = [], []

        def flush_ema():
            for i, probs in zip(pending_indexes, aggregate_temporal_probabilities(pending_probs, alpha=0.65)):
                predictions["cnn_ema"][i] = _label(probs, labels, threshold)
            pending_probs.clear()
            pending_indexes.clear()

        for i, (start, end, axes) in enumerate(windows):
            if not sensor_valid[i]:
                if probability_predictor is not None:
                    flush_ema()
                continue
            for name, predictor in predictors.items():
                prediction = predictor(axes)
                if prediction not in (*labels, ABSTAIN):
                    raise ValueError("unsupported prediction label")
                predictions[name][i] = prediction
            if probability_predictor is not None:
                if i and start != windows[i - 1][1]:
                    flush_ema()
                probs = list(probability_predictor(axes))
                if (len(probs) != len(labels) or not all(math.isfinite(v) and 0 <= v <= 1 for v in probs)
                        or not math.isclose(sum(probs), 1.0, rel_tol=1e-6, abs_tol=1e-6)):
                    # Invalid model output is an abstention, never smoothed
                    # into a confident prediction or carried into the next run.
                    flush_ema()
                    cnn_valid[i] = False
                    # Keep other independent model predictions measured; their
                    # sensor input was valid. CNN failure is counted separately.
                    continue
                predictions["cnn"][i] = _label(probs, labels, threshold)
                pending_probs.append(probs)
                pending_indexes.append(i)
        if probability_predictor is not None:
            flush_ema()

        # Separate model-specific validity from sensor validity. A bad CNN
        # output must not censor another arm of a paired evaluation.
        c = Counter(dict.fromkeys(("full_windows", "annotated_windows", "unscored_windows",
                                   "invalid_sensor_windows", "annotated_invalid_sensor_windows",
                                   "unknown_annotated_windows", "invalid_cnn_output_windows"), 0))
        for i, truth in enumerate(truths):
            c["full_windows"] += 1
            c["annotated_windows" if truth is not None else "unscored_windows"] += 1
            c["invalid_sensor_windows"] += not sensor_valid[i]
            c["annotated_invalid_sensor_windows"] += truth is not None and not sensor_valid[i]
            c["unknown_annotated_windows"] += truth == UNKNOWN_TRUTH
            c["invalid_cnn_output_windows"] += sensor_valid[i] and not cnn_valid[i]
        c["partial_tail_samples"] = annotations[-1].end - len(windows) * WIDTH if annotations else 0
        by_subject[str(subject)] = {"counts": dict(c), "classification": {}}
        for name in names:
            rows = []
            y_true, y_pred = [], []
            arm_valid = cnn_valid if name in cnn_names else sensor_valid
            for i, truth in enumerate(truths):
                p = predictions[name][i]
                if truth is not None:
                    y_true.append(truth)
                    y_pred.append(p)
                joins = (i > 0 and arm_valid[i] and arm_valid[i - 1]
                         and windows[i][0] == windows[i - 1][1])
                rows.append((joins,
                             (UNKNOWN if truth == UNKNOWN_TRUTH else truth) if arm_valid[i] else None,
                             UNKNOWN if p == ABSTAIN else p))
            totals[name][0].extend(y_true)
            totals[name][1].extend(y_pred)
            streams[name].append(rows)
            by_subject[str(subject)]["classification"][name] = {
                **classification_summary(y_true, y_pred, labels),
                "unscored_accepted_windows": sum(t is None and p != ABSTAIN
                                                  for t, p in zip(truths, predictions[name])),
            }
    if not subjects:
        raise ValueError("no evaluation subjects")
    return {
        "clock": "nominal MHEALTH sample index, 50 Hz; full 10 s nonoverlapping windows",
        "boundary_note": "fixed-window proxies; censored unknown annotation and missing sensor edges, not physical MG onset/offset",
        "by_subject": by_subject,
        "models": {
            name: {"classification": classification_summary(*totals[name], labels),
                   "episodes": score_episode_streams(streams[name], window_seconds=WIDTH // HZ, labels=labels)}
            for name in names
        },
    }
