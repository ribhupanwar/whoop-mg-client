"""Research-only transition/ordinary-motion rejection on MHEALTH wrist streams.

Research gate: not wired to any production path. CANDIDATE_ENABLED is False so
nothing here can influence shipping behaviour.

Paired arms on the same recovered streams (identical windowing and k=1 model):

  b0  baseline   episodes(minimum=1, bridge=0)      [existing baseline arm]
  t1  temporal   episodes(minimum=2, bridge=1)      [existing temporal arm]
  c1  periodicity veto on t1: a target decision abstains when the
      normalised autocorrelation peak of the acceleration norm inside the
      accepted cadence band is below a training-only floor
  c2  c1 plus a motion floor that drops near-still windows

Every threshold is computed from TRAIN subjects only (2,3,4,5) before any TEST
subject (8,9,10) is read. No test label selects or tunes a threshold. Windows
whose accepted label is unannotated stay unlabelled in exposure accounting, as
in the existing benchmark. Offline research only; no downloads.

Run:
  python -m tools.research_activity_mhealth_transition_rejection ROOT
"""
import argparse
import json
import math
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

HZ, WIDTH = 50, 500
DECIMATED_HZ = 10
CADENCE_LAGS = (3, 14)          # 0.71 Hz .. 3.3 Hz at 10 Hz
CANDIDATE_ENABLED = False

from tools.benchmark_activity_mhealth_stream import TARGETS, episodes, fixed_stream, score  # noqa: E402


def _mean(values):
    return sum(values) / len(values)


def capture_stream(lines, feature_fn):
    """Run exactly the production windowing while keeping the decimated axes.

    fixed_stream only calls feature_fn for fully valid blocks, so zip() over the
    windows and captured axes is order-exact and never fabricates a vector.
    """
    captured = []

    def wrapped(axes):
        captured.append(axes)
        return feature_fn(axes)

    windows, truth = fixed_stream(lines, wrapped)
    rows, cursor = [], 0
    for start, end, vector in windows:
        axes = None
        if vector is not None:
            axes = captured[cursor]
            cursor += 1
        rows.append((start, end, vector, axes))
    if cursor != len(captured):
        raise ValueError("window/axes capture desynchronised")
    return rows, truth


def _norm_series(axes):
    return [math.sqrt(x * x + y * y + z * z)
            for x, y, z in zip(axes[0], axes[1], axes[2])]


def periodicity(axes):
    """Normalised autocorrelation peak inside the cadence band (0 when still)."""
    series = _norm_series(axes)
    avg = _mean(series)
    centered = [v - avg for v in series]
    energy = sum(v * v for v in centered)
    if energy <= 1e-12:
        return 0.0
    best = 0.0
    for lag in range(CADENCE_LAGS[0], CADENCE_LAGS[1] + 1):
        numerator = sum(centered[i] * centered[i - lag] for i in range(lag, len(centered)))
        if numerator / energy > best:
            best = numerator / energy
    return best


def motion_rms(axes):
    """RMS of the frame-to-frame change of the acceleration norm."""
    series = _norm_series(axes)
    deltas = [b - a for a, b in zip(series, series[1:])]
    return math.sqrt(_mean([d * d for d in deltas]))


def _quantile(values, q):
    ordered = sorted(values)
    return ordered[max(0, min(len(ordered) - 1, math.ceil(len(ordered) * q) - 1))]


def _sample_labels(truth):
    labels = []
    for episode in truth:
        labels.extend([episode.label] * (episode.end - episode.start))
    return labels


def _dominant(labels, start, end):
    counts = {}
    for label in labels[start:end]:
        counts[label] = counts.get(label, 0) + 1
    return max(counts.items(), key=lambda kv: (kv[1], kv[0]))[0] if counts else None


def training_thresholds(streams):
    """Periodicity floor (10th pct) and motion floor (5th pct) on TRAIN only."""
    periodic, motion = [], []
    for rows, truth in streams:
        labels = _sample_labels(truth)
        for start, end, vector, axes in rows:
            if vector is None or axes is None:
                continue
            if _dominant(labels, start, end) not in TARGETS:
                continue
            periodic.append(periodicity(axes))
            motion.append(motion_rms(axes))
    if len(periodic) < 20 or len(motion) < 20:
        raise ValueError("insufficient training target windows")
    return _quantile(periodic, 0.10), _quantile(motion, 0.05)


def veto(rows, policy, period_floor, motion_floor=None):
    """Abstain on accepted target windows below the training-derived floors."""
    out = []
    for start, end, vector, axes in rows:
        label = policy.decide(vector, "mhealth-right-wrist-50hz-mean5-v1") if vector is not None else None
        if label in TARGETS and axes is not None:
            if periodicity(axes) < period_floor:
                label = None
            elif motion_floor is not None and motion_rms(axes) < motion_floor:
                label = None
        out.append((start, end, label, vector is not None))
    return out


def to_predictions(rows, policy):
    return [(start, end,
             policy.decide(vector, "mhealth-right-wrist-50hz-mean5-v1") if vector is not None else None,
             vector is not None)
            for start, end, vector, _ in rows]


def evaluate(root):
    from tools.benchmark_activity_mhealth import CALIBRATION, TEST, TRAIN, load
    from whoop.accuracy.activity_family import MHEALTH_DOMAIN, features
    from whoop.accuracy.activity_family_calibration import calibrate
    from whoop.accuracy.activity_family_neighbors import fit_neighbors

    train = [(v, y) for _, v, y in load(root, TRAIN) if y != "unknown_jump"]
    cal = [(v, y) for _, v, y in load(root, CALIBRATION) if y != "unknown_jump"]
    policy = calibrate(fit_neighbors(train, MHEALTH_DOMAIN, 1), cal, MHEALTH_DOMAIN)

    train_streams = []
    for subject in TRAIN:
        with (root / f"mHealth_subject{subject}.log").open(encoding="utf-8") as handle:
            train_streams.append(capture_stream(handle, features))
    period_floor, motion_floor = training_thresholds(train_streams)

    results = []
    for subject in TEST:
        with (root / f"mHealth_subject{subject}.log").open(encoding="utf-8") as handle:
            rows, truth = capture_stream(handle, features)
        plain = to_predictions(rows, policy)
        results.append(dict(
            subject=subject,
            b0=score(episodes(plain, 1, 0), truth),
            t1=score(episodes(plain, 2, 1), truth),
            c1=score(episodes(veto(rows, policy, period_floor), 2, 1), truth),
            c2=score(episodes(veto(rows, policy, period_floor, motion_floor), 2, 1), truth),
        ))
    return dict(period_floor=period_floor, motion_floor=motion_floor,
                candidate_enabled=CANDIDATE_ENABLED, results=results)


def pooled(results, arm):
    keys = results[0][arm]["exposure_s"].keys()
    return {
        "truth": sum(r[arm]["truth"] for r in results),
        "predicted": sum(r[arm]["predicted"] for r in results),
        "matched": sum(r[arm]["matched"] for r in results),
        "exposure_s": {k: sum(r[arm]["exposure_s"][k] for r in results) for k in keys},
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    args = parser.parse_args()
    report = evaluate(args.root)
    print(json.dumps({
        "period_floor": report["period_floor"],
        "motion_floor": report["motion_floor"],
        "candidate_enabled": report["candidate_enabled"],
        "per_subject": [
            {arm: {k: r[arm][k] for k in ("truth", "predicted", "matched")} | {"exposure_s": r[arm]["exposure_s"]}
             for arm in ("b0", "t1", "c1", "c2")}
            | {"subject": r["subject"]}
            for r in report["results"]
        ],
        "pooled": {arm: pooled(report["results"], arm) for arm in ("b0", "t1", "c1", "c2")},
    }, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
