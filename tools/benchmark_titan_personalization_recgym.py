"""Public repeat-session personalization comparison, separate normalized RecGym domain.

Bian & Lukowicz (2025), UCI RecGym DOI 10.24432/C5PW4K, CC BY 4.0.
The source's normalized sensor values are NOT interpreted as physical g/dps.
Uses existing RecGym wrist-only parser/features and existing TITAN prototype fit;
no new classifier, no MG transfer, no per-person identity output or model promotion.
"""
from __future__ import annotations

import argparse
from hashlib import sha256
import json
import zipfile
import zlib
from pathlib import Path

import numpy as np

from tools import research_activity_recgym as recgym
from tools.benchmark_titan_personalization import UNKNOWN, Session, Window, evaluate_sessions
from whoop.titan_activity_intelligence import OrientationMode, TitanFeatureVector

DOMAIN = "recgym-normalized-wrist-hybrid44-nonoverlap4s-v1"
LABELS = frozenset((UNKNOWN, *recgym.LABELS[1:]))


def prepare_sessions(streams):
    """Preserve the existing subject split; day 1 feedback, days 2–5 holdout.

    The published sample-order session clock is not an acquisition timestamp.
    Form disjoint complete 80-row windows before joining whole-window truth.
    Exact repeated sensor windows across recordings are rejected as ambiguous.
    """
    expected = {(p, day) for p in recgym.ROLE for day in range(1, 6)}
    identities = [(s["person"], s["day"]) for s in streams]
    if len(identities) != len(set(identities)) or set(identities) != expected:
        raise ValueError("public repeat-session census mismatch")
    owners = {}
    result = []
    for s in sorted(streams, key=lambda row: (row["person"], row["day"])):
        p, day = s["person"], s["day"]
        x, y = np.asarray(s["x"], dtype="<f4"), np.asarray(s["labels"])
        if (s["split"] != recgym.ROLE[p] or x.ndim != 2 or x.shape[1] != 6
                or y.ndim != 1 or len(x) != len(y) or len(x) < recgym.WIDTH
                or not np.isfinite(x).all() or not np.issubdtype(y.dtype, np.integer)
                or not ((0 <= y) & (y < len(recgym.LABELS))).all()):
            raise ValueError("invalid measured public sample/session")
        digest = sha256(np.ascontiguousarray(x).tobytes()).hexdigest()
        windows = []
        count = len(x) // recgym.WIDTH
        for begin in range(0, count, 256):
            n = min(256, count - begin)
            start, end = begin * recgym.WIDTH, (begin + n) * recgym.WIDTH
            block = x[start:end].reshape(n, recgym.WIDTH, 6)
            labels = y[start:end].reshape(n, recgym.WIDTH)
            vectors = recgym.features(block)["hybrid"]
            if vectors.shape != (n, 44) or not np.isfinite(vectors).all():
                raise ValueError("unexpected RecGym normalized descriptor")
            for signal, truth, vector in zip(block, labels, vectors, strict=True):
                window_digest = sha256(np.ascontiguousarray(signal).tobytes()).digest()
                if owners.setdefault(window_digest, (p, day)) != (p, day):
                    raise ValueError("exact sensor window repeated across public sessions")
                label = (recgym.LABELS[int(truth[0])] if (truth == truth[0]).all() else None)
                if label == "Null":
                    label = UNKNOWN
                # No physical posture is available from normalized inputs.
                # gamma_posture=0 in evaluate(), so this sentinel has no score contribution.
                feature = TitanFeatureVector(vector.astype(float).tolist(), (0.0, 0.0, 0.0),
                                             True, OrientationMode.MOUNT_INVARIANT)
                windows.append(Window(label, feature))
        role = {"train": "train", "cal": "calibration", "test": "feedback" if day == 1 else "holdout"}[s["split"]]
        result.append(Session(f"public-{p}", day, role, digest, tuple(windows)))
    return result


def evaluate(path, expected_sha256):
    if recgym.sha_file(path) != expected_sha256:
        raise ValueError("public archive digest mismatch")
    streams, audit = recgym.read_archive(path) if path.suffix.casefold() == ".zip" else recgym.read_csv(path)
    if audit["sourceSha256"] != expected_sha256:
        raise ValueError("public input changed during parsing")
    sessions = prepare_sessions(streams)
    report = evaluate_sessions(sessions, dimensions=44, labels=LABELS, domain=DOMAIN, gamma_posture=0.0)
    report["public_source"] = {
        "doi": "10.24432/C5PW4K", "sha256": expected_sha256,
        "source_rows": audit["sourceRows"], "wrist_rows": audit["wristRows"],
        "wrist_sessions": audit["wristSessions"], "wrist_people": audit["wristPeople"],
        "partial_tail_rows_not_scored": sum(len(s["x"]) % recgym.WIDTH for s in streams),
        "metadata_row_count_matches": audit["metadataRowCountMatches"],
        "feedback": "earlier independent public day-1 annotations simulate feedback; not a user's correction",
        "clock": "nominal sample ordering; no physical onset/offset or wall-time inference",
        "limits": "normalized corpus; upstream normalization fit scope unverified; no native MG equivalence",
    }
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("--sha256", required=True, help="exact independently verified public input SHA-256")
    args = parser.parse_args()
    try:
        result = evaluate(args.source, args.sha256)
    except (OSError, ValueError, TypeError, KeyError, IndexError, RuntimeError, EOFError,
            zipfile.BadZipFile, zlib.error, OverflowError) as error:
        parser.exit(2, f"Public personalization replay refused ({type(error).__name__}).\n")
    print(json.dumps(result, sort_keys=True, indent=2, allow_nan=False))


if __name__ == "__main__":
    main()
