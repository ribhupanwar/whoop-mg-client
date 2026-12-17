"""Offline, independent session score aggregation; never creates workouts.

Inputs must be complete, pre-qualified equal-width score chunks from one
known placement and one calibrated model. Policy values are explicit caller
choices, not recovered WHOOP parameters. No model is fitted or bundled.
"""
from dataclasses import dataclass
from math import fsum, isfinite


@dataclass(frozen=True)
class Chunk:
    start: int
    end: int
    domain: str
    placement: str
    probabilities: tuple[float, ...]


@dataclass(frozen=True)
class Decision:
    label: str | None
    suggestions: tuple[tuple[str, float], ...]
    reason: str
    chunks: int


def _bounds(start, end):
    if type(start) is not int or type(end) is not int or start < 0 or end <= start:
        raise ValueError('invalid half-open acquisition interval')


def _policy(value, name):
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not isfinite(value) or not 0 <= value <= 1:
        raise ValueError('invalid ' + name)


def aggregate_session(start, end, chunks, *, labels, domain, placement,
                      minimum_chunks, minimum_score, minimum_margin):
    """Return a label or abstain; no start/end discovery or runtime inference.

    Bounds are already-established acquisition intervals, not receipt times.
    Complete equal-size contiguous chunks are required. All score columns
    must use the supplied label order. A domain tag is a compatibility check,
    not proof of model calibration. Ties always abstain. Incomplete, mixed
    domain, or mixed placement inputs cannot produce suggestions or a label.
    """
    _bounds(start, end)
    _policy(minimum_score, 'minimum score')
    _policy(minimum_margin, 'minimum margin')
    if type(minimum_chunks) is not int or not 1 <= minimum_chunks <= 10000:
        raise ValueError('invalid minimum chunks')
    labels = tuple(labels)
    if (not 2 <= len(labels) <= 512 or any(not isinstance(s, str) or not s.strip() for s in labels)
            or len(set(labels)) != len(labels)):
        raise ValueError('invalid label order')
    if not isinstance(domain, str) or not domain.strip() or not isinstance(placement, str) or not placement.strip():
        raise ValueError('explicit domain and placement required')
    chunks = tuple(chunks)
    if len(chunks) > 10000:
        raise ValueError('chunk bound exceeded')
    def abstain(reason):
        return Decision(None, (), reason, len(chunks))
    if len(chunks) < minimum_chunks:
        return abstain('insufficient_chunks')
    cursor, width, rows = start, None, []
    for c in chunks:
        _bounds(c.start, c.end)
        if c.domain != domain or c.placement != placement:
            return abstain('domain_or_placement_mismatch')
        if width is None:
            width = c.end-c.start
        if c.start != cursor or c.end > end or c.end-c.start != width:
            return abstain('incomplete_or_nonuniform_coverage')
        cursor = c.end
        row = tuple(c.probabilities)
        if (len(row) != len(labels) or any(isinstance(v, bool) or not isinstance(v, (int, float))
                or not isfinite(v) or not 0 <= v <= 1 for v in row)
                or abs(fsum(row)-1) > 1e-6):
            return abstain('invalid_probability_row')
        rows.append(row)
    if cursor != end:
        return abstain('incomplete_or_nonuniform_coverage')
    scores = tuple(fsum(row[i] for row in rows)/len(rows) for i in range(len(labels)))
    ranked = sorted(zip(labels, scores), key=lambda x: (-x[1], x[0]))
    top = tuple(ranked[:3])
    winner, score = top[0]
    margin = score-top[1][1]
    if margin <= 1e-12 or score < minimum_score or margin < minimum_margin:
        return Decision(None, top, 'low_confidence', len(chunks))
    return Decision(winner, top, 'accepted', len(chunks))


def boundary_errors(reference_start, reference_end, estimate_start, estimate_end,
                    observed_at):
    """Compare one externally matched session; timestamps share clock/units.

    Positive errors mean late estimates. Decision latency is kept distinct
    from retrospective boundaries. This function does not match episodes.
    """
    _bounds(reference_start, reference_end)
    _bounds(estimate_start, estimate_end)
    if type(observed_at) is not int or observed_at < estimate_end:
        raise ValueError('decision precedes estimated end')
    overlap = max(0, min(reference_end, estimate_end)-max(reference_start, estimate_start))
    union = (reference_end-reference_start)+(estimate_end-estimate_start)-overlap
    return {'start_error': estimate_start-reference_start,
            'end_error': estimate_end-reference_end,
            'decision_after_estimated_end': observed_at-estimate_end,
            'decision_after_reference_end': observed_at-reference_end,
            'interval_iou': overlap/union}
