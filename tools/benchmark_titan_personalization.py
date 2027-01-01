"""Offline, session-disjoint TITAN personalization experiment; never promotes a model.

Uses existing strict CRC/direction R21 qualification and TITAN classifier/overlay.
All captures and label manifests remain local. Output is aggregate counts only.
"""
from __future__ import annotations

import argparse
from collections import Counter, defaultdict
from dataclasses import dataclass
from hashlib import sha256
from io import StringIO
import json
import math
from pathlib import Path
import re
import struct

from tools.benchmark_activity_mg_capture import reassemble
from tools.benchmark_activity_mg_labelled import CLOCK, Q15, capture_records
from tools.research.wad_raw_overlap_v51 import qualify
from whoop.accuracy.activity_hybrid import qualified_r21_features
from whoop.records import decode_v21
from whoop.titan_activity_intelligence import (
    OrientationMode, TitanFeatureVector, TitanPersonalizationOverlay,
    TitanSportSublabel, calibrate_titan_classifier, extract_titan_cardio_features,
    fit_titan_classifier, score_titan_classifier,
)
from whoop.titan_neural_shadow import classification_summary

FORMAT = "strap-titan-personalization-v1"
DOMAIN = "strap-r21-live-six-axis-100hz-mean10-titan43-v1"
WINDOW_MS = 10_000
UNKNOWN = "unknown"
ABSTAIN = "abstain"
LABELS = frozenset(label.value for label in TitanSportSublabel)
ROLES = ("train", "calibration", "feedback", "holdout")
LABEL_SOURCE = {role: "independent_annotation" for role in ROLES}
LABEL_SOURCE["feedback"] = "owner_confirmed"
CAPTURE_LIMIT = 64 * 1024 * 1024
MANIFEST_LIMIT = 1024 * 1024
MAX_SESSIONS = 64
MAX_DURATION_MS = 7_200_000
TRAIN_PER_CLASS_PER_SESSION = 24
OVERLAY_CAP = 6
SHA = re.compile(r"[0-9a-f]{64}")


@dataclass(frozen=True)
class Window:
    truth: str | None
    feature: TitanFeatureVector | None


@dataclass(frozen=True)
class Session:
    participant: str
    order: int
    role: str
    digest: str
    windows: tuple[Window, ...]
    # Absolute observed device-clock extent, kept private. For public adapters
    # these may be None when the published data have only session order.
    start: int | None = None
    end: int | None = None


def _identifier(value):
    return (isinstance(value, str) and 0 < len(value) <= 100
            and value == value.strip() and value.isprintable())


def validate_manifest(document):
    if not isinstance(document, dict) or (document.get("format"), document.get("domain"),
            document.get("clock")) != (FORMAT, DOMAIN, CLOCK):
        raise ValueError("unsupported personalization manifest or capture domain")
    entries = document.get("sessions")
    if not isinstance(entries, list) or not 1 <= len(entries) <= MAX_SESSIONS:
        raise ValueError("missing or excessive session entries")
    for entry in entries:
        if not isinstance(entry, dict):
            raise ValueError("invalid session entry")
        role = entry.get("role")
        if (not isinstance(role, str) or role not in ROLES
                or not _identifier(entry.get("participant"))
                or type(entry.get("order")) is not int or not 1 <= entry["order"] <= 100_000
                or not _identifier(entry.get("capture"))
                or not isinstance(entry.get("capture_sha256"), str)
                or not SHA.fullmatch(entry["capture_sha256"])
                or entry.get("sensor_position") != "wrist"
                or entry.get("annotation_source") != LABEL_SOURCE[role]
                or type(entry.get("duration_ms")) is not int
                or not WINDOW_MS <= entry["duration_ms"] <= MAX_DURATION_MS):
            raise ValueError("invalid session, source, wrist placement, duration or digest")
        annotations = entry.get("annotations")
        if not isinstance(annotations, list) or not annotations:
            raise ValueError("missing independent/owner-confirmed annotations")
        previous_end = 0
        for interval in annotations:
            if not isinstance(interval, dict):
                raise ValueError("invalid annotation")
            start, end, label = (interval.get(k) for k in ("start_ms", "end_ms", "label"))
            if (type(start) is not int or type(end) is not int
                    or not previous_end <= start < end <= entry["duration_ms"]
                    or not isinstance(label, str) or label not in LABELS
                    or (role == "feedback" and interval.get("confirmed") is not True)):
                raise ValueError("invalid, overlapping or unconfirmed annotation")
            previous_end = end
    return entries


def _qualified_feature(blocks):
    # Reuse the existing strict profile and descriptor qualification. No zero
    # filling, sensor units from the existing lossless decoder only.
    if (len(blocks) != 10 or not all(qualify(b) for b in blocks)
            or qualified_r21_features(blocks) is None):
        return None
    axes = [[] for _ in range(6)]
    for block in blocks:
        row = decode_v21(block, lossless=True)
        if row is None or len(row.accel_g) != 100 or len(row.gyro_dps) != 100:
            return None
        for axis, values in enumerate((*zip(*row.accel_g), *zip(*row.gyro_dps))):
            axes[axis].extend(sum(values[i:i + 10]) / 10 for i in range(0, 100, 10))
    feature = extract_titan_cardio_features(*axes, sample_rate_hz=10.0)
    return feature if _valid_feature(feature, 43) else None


def _valid_feature(feature, dimensions):
    return (isinstance(feature, TitanFeatureVector) and len(feature.features) == dimensions
            and feature.has_gyro is True and feature.orientation_mode == OrientationMode.MOUNT_INVARIANT
            and len(feature.posture_eg) == 3
            and all(math.isfinite(v) for v in (*feature.features, *feature.posture_eg)))


def _windows(blocks, annotations, duration_ms):
    """Form fixed clock windows before joining annotations; gaps are abstentions."""
    origin = last = None
    rows = {}
    # Do not silently relabel an invalid/conflicting timestamp as a new origin.
    # A recording with reversed/displaced Q15s cannot establish a clock.
    for block in blocks:
        if len(block) != 1232:
            raise ValueError("invalid live R21 length")
        _, unix, sub = struct.unpack_from("<IIH", block, 3)
        if sub >= Q15:
            raise ValueError("invalid live R21 acquisition clock")
        tick = unix * Q15 + sub
        if origin is None:
            origin = tick
        if last is not None and tick < last:
            raise ValueError("reversed live R21 acquisition clock")
        delta = tick - origin
        if delta % Q15 or delta * 1000 >= duration_ms * Q15:
            raise ValueError("live R21 lies outside declared fixed recording clock")
        offset = delta // Q15
        if offset in rows and rows[offset] != block:
            raise ValueError("conflicting duplicate live R21 second")
        rows[offset] = block
        last = tick
    if origin is None:
        raise ValueError("recording has no live R21 headers")
    windows, sensor_hashes = [], set()
    annotation = 0
    for start in range(0, duration_ms - WINDOW_MS + 1, WINDOW_MS):
        end = start + WINDOW_MS
        batch = [rows.get(i) for i in range(start // 1000, end // 1000)]
        feature = _qualified_feature(batch) if all(b is not None for b in batch) else None
        if feature is not None:
            # Detect exact motion copies even if a capture is rewrapped with
            # different timestamps/indices or transport headers. Identical
            # complete ten-second sensor arrays across sessions are ambiguous.
            sensor_hashes.add(sha256(b"".join(b[20:620] + b[632:1232] for b in batch)).digest())
        while annotation < len(annotations) and annotations[annotation]["end_ms"] <= start:
            annotation += 1
        interval = annotations[annotation] if annotation < len(annotations) else None
        truth = (interval["label"] if interval is not None and interval["start_ms"] <= start
                 and end <= interval["end_ms"] else None)
        windows.append(Window(truth, feature))
    return tuple(windows), origin, origin + (duration_ms * Q15 + 999) // 1000, sensor_hashes


def _unique_object(pairs):
    ordered = {}
    for key, value in pairs:
        if key in ordered:
            raise ValueError("duplicate JSON object key")
        ordered[key] = value
    return ordered


def _read_bounded(path, limit):
    with path.open("rb") as handle:
        raw = handle.read(limit + 1)
    if not raw or len(raw) > limit:
        raise ValueError("empty or excessive local input")
    return raw


def load_sessions(document, directory):
    """Read immutable local captures; reject exact reused frames and paths."""
    root = directory.resolve()
    paths, seen_frames, seen_motion = set(), set(), set()
    result = []
    for entry in validate_manifest(document):
        supplied = Path(entry["capture"])
        if supplied.is_absolute():
            raise ValueError("capture must be relative to manifest directory")
        path = (root / supplied).resolve(strict=True)
        if root not in path.parents or not path.is_file() or path in paths:
            raise ValueError("capture outside local directory or reused path")
        paths.add(path)
        raw = _read_bounded(path, CAPTURE_LIMIT)
        digest = sha256(raw).hexdigest()
        if digest != entry["capture_sha256"]:
            raise ValueError("local capture digest mismatch")
        # Preserve the existing capture parser's marker boundary and strict AA01 rules.
        # Reject duplicate JSON keys before handing the object to that parser.
        def unique_rows():
            for line in StringIO(raw.decode("utf-8")):
                if line.strip():
                    row = json.loads(line, object_pairs_hook=_unique_object)
                    yield json.dumps(row, separators=(",", ":"), allow_nan=False)
        frames = reassemble(capture_records(unique_rows()))
        blocks = []
        for route, data in frames:
            if data[:2] == b"\x2b\x15":
                if route != "fd4b0005_data":
                    raise ValueError("unexpected live R21 route")
                blocks.append(data)
        # Transport-neutral exact inners prevent repacking the same frame in
        # another session (CRC direction and frame/log equality already proven).
        hashes = {sha256(block).digest() for block in blocks}
        if hashes & seen_frames:
            raise ValueError("live R21 frame repeated across recordings")
        seen_frames.update(hashes)
        windows, start, end, motion = _windows(blocks, entry["annotations"], entry["duration_ms"])
        if motion & seen_motion:
            raise ValueError("exact qualified motion window repeated across recordings")
        seen_motion.update(motion)
        result.append(Session(entry["participant"], entry["order"], entry["role"],
                              digest, windows, start, end))
    return result


def _validate_split(sessions, dimensions, labels):
    groups = {role: set() for role in ROLES}
    identities, digests = set(), set()
    by_person = defaultdict(list)
    if not 1 <= len(sessions) <= MAX_SESSIONS:
        raise ValueError("invalid session count")
    for s in sessions:
        identity = (s.participant, s.order)
        if (s.role not in ROLES or not _identifier(s.participant) or type(s.order) is not int
                or s.order < 1 or identity in identities or not SHA.fullmatch(s.digest)
                or s.digest in digests or not s.windows
                or ((s.start is None) != (s.end is None))
                or (s.start is not None and not s.start < s.end)):
            raise ValueError("invalid/reused session identity or source")
        identities.add(identity)
        digests.add(s.digest)
        if any((w.truth is not None and w.truth not in labels)
               or (w.feature is not None and not _valid_feature(w.feature, dimensions))
               for w in s.windows):
            raise ValueError("invalid feature or truth in session")
        groups[s.role].add(s.participant)
        by_person[s.participant].append(s)
    if (not all(groups.values()) or groups["feedback"] != groups["holdout"]
            or groups["train"] & groups["calibration"]
            or (groups["train"] | groups["calibration"]) & groups["feedback"]):
        raise ValueError("global subject split or feedback/holdout participant mismatch")
    for person, rows in by_person.items():
        ordered = sorted(rows, key=lambda s: s.order)
        if any(a.end is not None and b.start is not None and a.end > b.start
               for a, b in zip(ordered, ordered[1:])):
            raise ValueError("overlapping or reversed session clock")
        if person in groups["feedback"]:
            if max(s.order for s in rows if s.role == "feedback") >= min(s.order for s in rows if s.role == "holdout"):
                raise ValueError("feedback must precede every held-out session")
    return groups


def _guarded_prediction(base, personalized, bundle):
    """A shadow overlay cannot turn unqualified input into a confident label.

    A different proposed class also needs its original (unpersonalized)
    calibrated similarity and OOD support. The overlay never supplies its
    own evidence of belonging to the original training domain.
    """
    if base.accepted_label is None or personalized.accepted_label is None:
        return ABSTAIN
    label = personalized.accepted_label
    if label == base.accepted_label:
        return label
    original = next((c for c in base.top_candidates if c.label == label), None)
    limits = bundle.limits.get(label)
    if (original is None or limits is None or limits.n_cal < 3
            or original.score < limits.min_score or original.z_rms > limits.max_z_rms):
        return ABSTAIN
    return label


def _metric_rows(truth, predictions, labels):
    return classification_summary(truth, predictions, labels,
                                  unknown_label=UNKNOWN, abstain_label=ABSTAIN)


def evaluate_sessions(sessions, *, dimensions=43, labels=LABELS, domain=DOMAIN, gamma_posture=0.45):
    """Compare baseline, existing raw overlay and guarded shadow on later sessions.

    Fit/limits on globally disjoint subjects; frozen per-person overlay sees
    earlier confirmed examples only. No calibration or fitting on holdout.
    """
    sessions = sorted(sessions, key=lambda s: (s.participant, s.order))
    groups = _validate_split(sessions, dimensions, labels)
    coverage = {}
    for role in ROLES:
        rows = [w for s in sessions if s.role == role for w in s.windows]
        coverage[role] = {"participants": len(groups[role]),
                          "sessions": sum(s.role == role for s in sessions),
                          "windows": len(rows), "annotated": sum(w.truth is not None for w in rows),
                          "missing_signal": sum(w.feature is None for w in rows),
                          "annotated_missing_signal": sum(w.feature is None and w.truth is not None for w in rows),
                          "annotated_labels": dict(Counter(w.truth for w in rows if w.truth is not None)),
                          "qualified_labels": dict(Counter(w.truth for w in rows
                                                          if w.truth is not None and w.feature is not None))}
    report = {"domain": domain, "shadow_only": True, "production_changed": False,
              "coverage": coverage, "evaluation_ready": False, "promotion_eligible": False}
    training = defaultdict(list)
    for s in sessions:
        if s.role != "train":
            continue
        for label in sorted(labels - {UNKNOWN}):
            rows = [w.feature for w in s.windows if w.truth == label and w.feature is not None]
            # Fixed deterministic cap per session/class, chosen before outcomes.
            if len(rows) > TRAIN_PER_CLASS_PER_SESSION:
                rows = [rows[i * len(rows) // TRAIN_PER_CLASS_PER_SESSION]
                        for i in range(TRAIN_PER_CLASS_PER_SESSION)]
            training[label].extend(rows)
    training = {label: rows for label, rows in training.items() if rows}
    known = tuple(sorted(training))
    if len(known) < 2 or any(len(rows) < 3 for rows in training.values()):
        return {**report, "blocker": "insufficient_training_classes"}
    # Never silently treat an untrained named activity as unlabelled/Unknown.
    if any(w.truth not in (None, UNKNOWN, *known) for s in sessions for w in s.windows):
        return {**report, "blocker": "named_class_missing_from_training"}
    cal = [w for s in sessions if s.role == "calibration" for w in s.windows if w.feature is not None]
    ood = [w.feature for w in cal if w.truth == UNKNOWN]
    if len(ood) < 3:
        return {**report, "blocker": "insufficient_explicit_calibration_unknowns"}
    bundle = calibrate_titan_classifier(
        fit_titan_classifier(training, k_per_class=2, top_k=3, gamma_posture=gamma_posture),
        [(w.truth, w.feature) for w in cal if w.truth in training], ood_rows=ood,
    )
    if set(bundle.limits) != set(known):
        return {**report, "blocker": "insufficient_correct_calibration_per_class"}
    feedback = {p: TitanPersonalizationOverlay(bundle, max_per_class=OVERLAY_CAP) for p in groups["feedback"]}
    for s in sessions:
        if s.role == "feedback":
            for w in s.windows:
                if w.feature is not None and w.truth in training:
                    feedback[s.participant].record_confirmed_example(w.truth, w.feature, user_confirmed=True)
    if any(not overlay.total_exemplars() for overlay in feedback.values()):
        return {**report, "blocker": "target_without_qualified_prior_feedback"}
    test = [w for s in sessions if s.role == "holdout" for w in s.windows]
    if (any(not any(w.truth == label and w.feature is not None for w in test) for label in (*known, UNKNOWN))
            or any(not any(w.truth is not None and w.feature is not None for w in s.windows)
                   for s in sessions if s.role == "holdout")):
        return {**report, "blocker": "insufficient_independent_holdout_coverage"}
    arms = ("baseline", "raw_overlay_research", "guarded_overlay_research")
    predictions = {name: [] for name in arms}
    truth = []
    changed_after_reject = Counter(dict.fromkeys(arms, 0))
    per_subject = defaultdict(lambda: ([], {name: [] for name in arms}))
    unscored_predictions = Counter(dict.fromkeys(arms, 0))
    for s in sessions:
        if s.role != "holdout":
            continue
        for w in s.windows:
            if w.feature is None:
                chosen = (ABSTAIN,) * 3
            else:
                base = score_titan_classifier(w.feature, bundle)
                personal = score_titan_classifier(w.feature, bundle, overlay=feedback[s.participant])
                chosen = (base.accepted_label or ABSTAIN, personal.accepted_label or ABSTAIN,
                          _guarded_prediction(base, personal, bundle))
            for arm, prediction in zip(arms, chosen, strict=True):
                changed_after_reject[arm] += chosen[0] == ABSTAIN and prediction != ABSTAIN
                unscored_predictions[arm] += w.truth is None and prediction != ABSTAIN
            if w.truth is not None:
                truth.append(w.truth)
                per_subject[s.participant][0].append(w.truth)
                for arm, prediction in zip(arms, chosen, strict=True):
                    predictions[arm].append(prediction)
                    per_subject[s.participant][1][arm].append(prediction)
    # No identifying values / vectors / learned parameters / raw times in report.
    summaries = {name: _metric_rows(truth, predictions[name], known) for name in arms}
    subject_macro = {}
    for name in arms:
        per = [_metric_rows(t, pred[name], known) for t, pred in per_subject.values()]
        defined = [m["accepted_precision_including_unknown"] for m in per
                   if m["accepted_precision_including_unknown"] is not None]
        subject_macro[name] = {"mean_precision_over_defined_subjects": sum(defined) / len(defined) if defined else None,
                               "precision_subjects": len(defined), "subjects": len(per)}
    return {**report, "evaluation_ready": True, "known_labels": list(known),
            "training_examples": sum(map(len, training.values())),
            "feedback_exemplars": sum(o.total_exemplars() for o in feedback.values()),
            "calibration_unknown_examples": len(ood), "heldout_annotated_windows": len(truth),
            "accepted_after_baseline_rejection": dict(changed_after_reject),
            "unscored_accepted_windows": dict(unscored_predictions), "pooled": summaries,
            "subject_macro": subject_macro, "promotion_eligible": False}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path, help="private local manifest; never upload")
    args = parser.parse_args()
    try:
        document = json.loads(_read_bounded(args.manifest, MANIFEST_LIMIT).decode("utf-8"),
                              object_pairs_hook=_unique_object)
        result = evaluate_sessions(load_sessions(document, args.manifest.parent))
    except (OSError, UnicodeError, ValueError, TypeError, IndexError, KeyError, OverflowError, struct.error):
        # Keep path/identifier/row content out of error output.
        parser.exit(2, "Personalization replay refused: invalid or inaccessible local evidence.\n")
    print(json.dumps(result, sort_keys=True, indent=2, allow_nan=False))


if __name__ == "__main__":
    main()
