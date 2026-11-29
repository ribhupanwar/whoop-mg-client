"""Experimental WHOOP-style overnight HRV/RHR weighting, NOT WHOOP coefficients.

Source basis: WHOOP Recovery support and published WHOOP wearable methods:
exclude wake/low quality, favor later-night and likely slow-wave epochs.
Weights below are illustrative sensitivity parameters, not reverse-engineered.
Never use as production HRV, RHR, or Recovery without held-out validation.
"""
from dataclasses import dataclass
from math import isfinite, sqrt


@dataclass(frozen=True)
class NightEpoch:
    start_unix: int
    rr_ms: tuple[float, ...]
    hr_bpm: float | None
    sws_probability: float | None
    awake: bool = False
    quality_ok: bool = True


@dataclass(frozen=True)
class OvernightCandidate:
    hrv_rmssd_ms: float | None
    rhr_bpm: float | None
    accepted_epochs: int
    total_epochs: int


def estimate_weighted_night(
    epochs: list[NightEpoch], *,
    late_night_gain: float = 1.0,
    sws_gain: float = 1.0,
    min_rr_count: int = 12,
) -> OvernightCandidate:
    """Weighted mean of per-epoch RMSSD and HR, with explicit coverage gates.

    A candidate's RMSSD is computed within each epoch, never across epoch
    boundaries. RHR uses supplied measured HR, not 60_000/mean RR. Each
    epoch is treated as a 30-second bin, timestamps must be unique.
    """
    if not (isfinite(late_night_gain) and isfinite(sws_gain)):
        raise ValueError("gains must be finite")
    if late_night_gain < 0 or sws_gain < 0 or min_rr_count < 2:
        raise ValueError("invalid weighting parameters")
    if any(e.start_unix % 30 for e in epochs):
        raise ValueError("epochs must be on a 30-second grid")
    times = [e.start_unix for e in epochs]
    if len(times) != len(set(times)):
        raise ValueError("duplicate epochs")
    if not epochs:
        return OvernightCandidate(None, None, 0, 0)
    ordered = sorted(epochs, key=lambda e: e.start_unix)
    start, end = ordered[0].start_unix, ordered[-1].start_unix
    hrv_weighted = hrv_weight = hr_weighted = hr_weight = 0.0
    accepted = 0
    for e in ordered:
        if e.awake or not e.quality_ok:
            continue
        p = e.sws_probability
        if p is not None and (not isfinite(p) or not 0 <= p <= 1):
            continue
        progress = (e.start_unix - start) / (end - start) if end > start else 1.0
        weight = (1 + late_night_gain * progress) * (1 + sws_gain * (p or 0))
        if not isfinite(weight) or weight <= 0:
            continue
        rr = e.rr_ms
        valid_rr = len(rr) >= min_rr_count and all(
            isfinite(x) and 300 <= x <= 2000 for x in rr
        )
        hr_valid = e.hr_bpm is not None and isfinite(e.hr_bpm) and 35 <= e.hr_bpm <= 220
        if not (valid_rr or hr_valid):
            continue
        accepted += 1
        if valid_rr:
            rmssd = sqrt(sum((b-a)**2 for a,b in zip(rr, rr[1:])) / (len(rr)-1))
            hrv_weighted += weight * rmssd
            hrv_weight += weight
        if hr_valid:
            hr_weighted += weight * e.hr_bpm
            hr_weight += weight
    return OvernightCandidate(
        hrv_weighted / hrv_weight if hrv_weight else None,
        hr_weighted / hr_weight if hr_weight else None,
        accepted, len(epochs)
    )
