"""Research-only 30-second sleep-stage parity metrics.

No staging model is changed here. Missing reference/prediction epochs are
excluded from paired accuracy and counted as coverage failures. Do not infer
PSG agreement from WHOOP-labelled comparisons.
"""
from collections import Counter
from dataclasses import dataclass

STAGES = ("wake", "light", "deep", "rem")


@dataclass(frozen=True)
class StageParity:
    reference_epochs: int
    paired_epochs: int
    coverage: float
    accuracy: float | None
    macro_f1: float | None
    kappa: float | None
    confusion: dict[str, dict[str, int]]


def compare_stage_epochs(reference: dict[int, str], predicted: dict[int, str]) -> StageParity:
    """Compare timestamp-aligned 30-second epoch-start Unix seconds."""
    for mapping in (reference, predicted):
        if any(not isinstance(t, int) or t % 30 != 0 for t in mapping):
            raise ValueError("epoch keys must be 30-second-aligned Unix seconds")
        if any(stage not in STAGES for stage in mapping.values()):
            raise ValueError("unknown sleep-stage label")
    common = sorted(reference.keys() & predicted.keys())
    n = len(common)
    matrix = {a: {b: 0 for b in STAGES} for a in STAGES}
    for t in common:
        matrix[reference[t]][predicted[t]] += 1
    coverage = n / len(reference) if reference else 0.0
    if not n:
        return StageParity(len(reference), 0, coverage, None, None, None, matrix)
    correct = sum(matrix[s][s] for s in STAGES)
    f1 = []
    for s in STAGES:
        tp = matrix[s][s]
        fp = sum(matrix[r][s] for r in STAGES if r != s)
        fn = sum(matrix[s][p] for p in STAGES if p != s)
        f1.append(2 * tp / (2 * tp + fp + fn) if (2 * tp + fp + fn) else 0.0)
    ref_counts = Counter(reference[t] for t in common)
    pred_counts = Counter(predicted[t] for t in common)
    expected = sum(ref_counts[s] * pred_counts[s] for s in STAGES) / (n * n)
    observed = correct / n
    kappa = (observed - expected) / (1 - expected) if expected < 1 else (1.0 if observed == 1 else None)
    return StageParity(len(reference), n, coverage, observed, sum(f1) / len(STAGES), kappa, matrix)
