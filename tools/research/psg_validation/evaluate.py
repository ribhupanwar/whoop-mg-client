#!/usr/bin/env python3
"""Evaluate frozen, out-of-subject predictions against a separate PSG epoch grid.

No training, resampling, threshold fitting or automatic STRAP signal adapter is
performed here. Missing predictions remain unclassified. Standard library only.
"""
import argparse
from collections import defaultdict
import csv
import hashlib
import json
import math
from pathlib import Path
import random
import statistics

STAGES = ("wake", "light", "deep", "rem")
UNKNOWN = "unclassified"
LABELS = STAGES + (UNKNOWN,)
KEY_COLUMNS = ("subject_id", "night_id", "epoch_start_s")


def divide(a, b):
    return a / b if b else None


def read_csv(path, label_column):
    with Path(path).open(newline="") as f:
        reader = csv.DictReader(f)
        required = set(KEY_COLUMNS) | {label_column}
        if not required <= set(reader.fieldnames or ()):
            raise ValueError(f"{path}: required columns {sorted(required)}")
        result = {}
        for line, row in enumerate(reader, 2):
            if not row["subject_id"] or not row["night_id"]:
                raise ValueError(f"{path}:{line}: empty participant/night")
            if "duration_s" in row and float(row["duration_s"]) != 30:
                raise ValueError("only complete 30-second PSG epochs are supported")
            t = float(row["epoch_start_s"])
            if not math.isfinite(t):
                raise ValueError(f"{path}:{line}: nonfinite timestamp")
            key = (row["subject_id"], row["night_id"], t)
            if key in result:
                raise ValueError(f"{path}:{line}: duplicate epoch {key}")
            value = row[label_column].strip().lower() or UNKNOWN
            if value not in LABELS:
                raise ValueError(f"{path}:{line}: map labels explicitly to {LABELS}: {value!r}")
            record = {label_column: value}
            if label_column == "truth":
                quiet = row.get("quiet", "").strip().lower()
                if quiet not in ("", "true", "false"):
                    raise ValueError(f"{path}:{line}: quiet must be true, false, or empty")
                record["quiet"] = {"": None, "true": True, "false": False}[quiet]
                lights_off = row.get("lights_off_s", "").strip()
                record["lights_off_s"] = float(lights_off) if lights_off else None
                if record["lights_off_s"] is not None and not math.isfinite(record["lights_off_s"]):
                    raise ValueError("nonfinite lights-off time")
            result[key] = record
    return result


def validate_split(manifest, subjects):
    """Evaluate a single frozen outer fold, never split epochs at random."""
    groups = []
    for name in ("train_subjects", "validation_subjects", "test_subjects"):
        values = manifest.get(name)
        if not isinstance(values, list) or any(not isinstance(x, str) or not x for x in values):
            raise ValueError(f"manifest requires {name}: list of participant strings")
        if len(values) != len(set(values)):
            raise ValueError(f"duplicate participant in {name}")
        groups.append(set(values))
    if any(groups[a] & groups[b] for a, b in ((0, 1), (0, 2), (1, 2))):
        raise ValueError("participant leakage across train/validation/test")
    if subjects != groups[2]:
        raise ValueError("PSG subjects must exactly equal frozen test_subjects")
    if not subjects:
        raise ValueError("empty test cohort")
    if not manifest.get("frozen_model_id") or not manifest.get("preprocessing_id"):
        raise ValueError("manifest requires frozen_model_id and preprocessing_id")


def align(truth, predictions):
    if set(predictions) - set(truth):
        raise ValueError("prediction epochs outside the independent PSG grid")
    rows = []
    for key in sorted(truth):
        row = dict(truth[key], subject_id=key[0], night_id=key[1], epoch_start_s=key[2])
        row["prediction"] = predictions.get(key, {}).get("prediction", UNKNOWN)
        row["prediction_row_present"] = key in predictions
        rows.append(row)
    nights = defaultdict(list)
    for row in rows:
        nights[row["subject_id"], row["night_id"]].append(row)
    for night in nights.values():
        for a, b in zip(night, night[1:]):
            gap = b["epoch_start_s"] - a["epoch_start_s"]
            if gap < 30 or abs(gap / 30 - round(gap / 30)) > 1e-9:
                raise ValueError("PSG grid must contain nonoverlapping aligned 30-second epochs")
        lights_off = {r["lights_off_s"] for r in night if r["lights_off_s"] is not None}
        if len(lights_off) > 1:
            raise ValueError("inconsistent lights-off times within a night")
    return rows


def classification(rows, include_abstentions):
    rows = [r for r in rows if r["truth"] in STAGES and (include_abstentions or r["prediction"] in STAGES)]
    matrix = [[0 for _ in LABELS] for _ in STAGES]
    for row in rows:
        matrix[STAGES.index(row["truth"])][LABELS.index(row["prediction"])] += 1
    n = len(rows)
    by_stage = {}
    for i, stage in enumerate(STAGES):
        tp = matrix[i][i]
        support = sum(matrix[i])
        predicted = sum(r[i] for r in matrix)
        by_stage[stage] = {"precision": divide(tp, predicted), "recall": divide(tp, support),
                           "f1": divide(2 * tp, support + predicted), "support": support,
                           "predicted": predicted}
    observed = divide(sum(matrix[i][i] for i in range(4)), n)
    expected = divide(sum(sum(matrix[i]) * sum(row[i] for row in matrix) for i in range(4)), n * n)
    kappa = (observed - expected) / (1 - expected) if expected is not None and expected < 1 else None
    return {"epochs": n, "matrix_rows": list(STAGES), "matrix_columns": list(LABELS),
            "confusion_matrix": matrix, "per_stage": by_stage,
            "macro_f1_fixed4": sum(s["f1"] or 0 for s in by_stage.values()) / 4 if n else None,
            "cohen_kappa": kappa,
            "sleep_sensitivity": divide(sum(r["prediction"] in STAGES[1:] for r in rows if r["truth"] in STAGES[1:]), sum(r["truth"] in STAGES[1:] for r in rows)),
            "wake_sensitivity": by_stage["wake"]["recall"]}


def onset(rows, column, minimum_epochs):
    run = []
    previous = None
    # Starting in sleep is left-censored: its true onset may precede the grid.
    unknown_before = bool(rows and rows[0][column] in STAGES[1:])
    for row in rows:
        timestamp, stage = row["epoch_start_s"], row[column]
        if previous is not None and timestamp != previous + 30:
            run = []
            unknown_before = True
        previous = timestamp
        if stage == UNKNOWN:
            unknown_before = True
        if stage in STAGES[1:]:
            run.append(timestamp)
            if len(run) >= minimum_epochs:
                return {"time_s": run[0], "censored_by_prior_missing": unknown_before}
        else:
            run = []
    return {"time_s": None, "censored_by_prior_missing": unknown_before}


def night_metrics(rows):
    nights = defaultdict(list)
    for row in rows:
        nights[row["subject_id"], row["night_id"]].append(row)
    result = []
    for (subject, night), values in sorted(nights.items()):
        values = sorted(values, key=lambda r: r["epoch_start_s"])
        known = [r for r in values if r["truth"] in STAGES]
        durations = {s: {"truth_minutes": sum(r["truth"] == s for r in known) / 2,
                         "prediction_minutes": sum(r["prediction"] == s for r in known) / 2} for s in STAGES}
        for record in durations.values():
            record["bias_minutes"] = record["prediction_minutes"] - record["truth_minutes"] if known else None
        lights_off = next((r["lights_off_s"] for r in values if r["lights_off_s"] is not None), None)
        onsets = {}
        for name, count in (("first_sleep", 1), ("sustained_5_minutes", 10)):
            onset_rows = [r for r in values if lights_off is None or r["epoch_start_s"] >= lights_off]
            observed = {c: onset(onset_rows, c, count) for c in ("truth", "prediction")}
            comparable = all(v["time_s"] is not None and not v["censored_by_prior_missing"] for v in observed.values())
            observed["error_minutes"] = (observed["prediction"]["time_s"] - observed["truth"]["time_s"]) / 60 if comparable else None
            observed["latency_error_minutes"] = observed["error_minutes"] if lights_off is not None else None
            observed["lights_off_s"] = lights_off
            onsets[name] = observed
        result.append({"subject_id": subject, "night_id": night, "durations": durations,
                       "unclassified_prediction_minutes_on_known_truth": sum(r["prediction"] == UNKNOWN for r in known) / 2,
                       "onset": onsets})
    return result


def summarize(rows):
    known = [r for r in rows if r["truth"] in STAGES]
    classified = [r for r in known if r["prediction"] in STAGES]
    quiet = [r for r in classified if r["quiet"] is True]
    quiet_truth_wake = [r for r in quiet if r["truth"] == "wake"]
    quiet_truth_sleep = [r for r in quiet if r["truth"] != "wake"]
    return {"total_grid_epochs": len(rows), "known_truth_epochs": len(known),
            "unknown_truth_epochs": len(rows) - len(known),
            "unclassified_prediction_epochs_on_known_truth": len(known) - len(classified),
            "missing_prediction_rows": sum(not r["prediction_row_present"] for r in rows),
            "coverage_on_known_truth": divide(len(classified), len(known)),
            "classified_only": classification(rows, False),
            "abstention_inclusive": classification(rows, True),
            "quiet_awake": {
                "interpretation": "quiet is an externally supplied, frozen motion predicate; not a PSG annotation of subjective wakefulness",
                "quiet_known_truth_epochs": sum(r["quiet"] is True for r in known),
                "quiet_classified_epochs": len(quiet),
                "classified_quiet_wake_epochs": len(quiet_truth_wake),
                "classified_quiet_sleep_epochs": len(quiet_truth_sleep),
                "false_negative_rate_classified": divide(sum(r["prediction"] != "wake" for r in quiet_truth_wake), len(quiet_truth_wake)),
                "false_positive_rate_classified": divide(sum(r["prediction"] == "wake" for r in quiet_truth_sleep), len(quiet_truth_sleep)),
            }, "nights": night_metrics(rows)}


def participant_summary(rows):
    result = summarize(rows)
    values = {"macro_f1_fixed4": result["abstention_inclusive"]["macro_f1_fixed4"],
              "cohen_kappa": result["abstention_inclusive"]["cohen_kappa"],
              "coverage": result["coverage_on_known_truth"]}
    for stage in STAGES:
        for metric in ("precision", "recall", "f1"):
            values[stage + "_" + metric] = result["abstention_inclusive"]["per_stage"][stage][metric]
        biases = [n["durations"][stage]["bias_minutes"] for n in result["nights"] if n["durations"][stage]["bias_minutes"] is not None]
        values[stage + "_duration_bias_minutes"] = statistics.mean(biases) if biases else None
    for metric in ("sleep_sensitivity", "wake_sensitivity"):
        values[metric] = result["abstention_inclusive"][metric]
    for metric in ("false_positive_rate_classified", "false_negative_rate_classified"):
        values["quiet_" + metric] = result["quiet_awake"][metric]
    for name in ("first_sleep", "sustained_5_minutes"):
        errors = [n["onset"][name]["error_minutes"] for n in result["nights"] if n["onset"][name]["error_minutes"] is not None]
        values[name + "_onset_bias_minutes"] = statistics.mean(errors) if errors else None
    return values


def bootstrap_participants(rows, repeats=1000, seed=515):
    """Equal-participant mean, resampling complete participants (all their nights)."""
    groups = defaultdict(list)
    for row in rows:
        groups[row["subject_id"]].append(row)
    values = [participant_summary(group) for _, group in sorted(groups.items())]
    if repeats < 0:
        raise ValueError("bootstrap repetitions must be nonnegative")
    if len(values) < 2 or repeats == 0:
        return {"method": "participant mean percentile bootstrap", "participants": len(values), "intervals": None}
    rng = random.Random(seed)
    samples = {key: [] for key in values[0]}
    for _ in range(repeats):
        selected = [rng.choice(values) for _ in values]
        for key in samples:
            usable = [v[key] for v in selected if v[key] is not None]
            if usable:
                samples[key].append(statistics.mean(usable))
    intervals = {}
    for key, draws in samples.items():
        draws.sort()
        originals = [v[key] for v in values if v[key] is not None]
        intervals[key] = {"participant_mean": statistics.mean(originals) if originals else None,
                          "usable_participants": len(originals), "valid_bootstrap_draws": len(draws),
                          "lower_95": draws[int(0.025 * (len(draws) - 1))] if draws else None,
                          "upper_95": draws[int(0.975 * (len(draws) - 1))] if draws else None}
    return {"method": "equal-participant mean percentile bootstrap; all nights kept within participant",
            "participants": len(values), "repetitions": repeats, "seed": seed, "intervals": intervals}


def evaluate(truth_path, predictions_path, split_path, repeats=1000):
    truth, predictions = read_csv(truth_path, "truth"), read_csv(predictions_path, "prediction")
    manifest = json.loads(Path(split_path).read_text())
    validate_split(manifest, {key[0] for key in truth})
    rows = align(truth, predictions)
    result = summarize(rows)
    result["participant_confidence_intervals"] = bootstrap_participants(rows, repeats)
    result["provenance"] = {"manifest": manifest, "files_sha256": {name: hashlib.sha256(Path(p).read_bytes()).hexdigest() for name, p in (("truth", truth_path), ("predictions", predictions_path), ("split", split_path))}}
    return result


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--truth", type=Path, required=True)
    p.add_argument("--predictions", type=Path, required=True)
    p.add_argument("--split", type=Path, required=True)
    p.add_argument("--output", type=Path, required=True)
    p.add_argument("--bootstrap", type=int, default=1000)
    args = p.parse_args()
    result = evaluate(args.truth, args.predictions, args.split, args.bootstrap)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(result, indent=2, allow_nan=False) + "\n")
    print(f"evaluated {result['known_truth_epochs']} PSG epochs; coverage={result['coverage_on_known_truth']}")


if __name__ == "__main__":
    main()
