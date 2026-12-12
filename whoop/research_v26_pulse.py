"""Research-only V26 optical pulse evidence (Python twin of Swift V26PulseEvidence).

This is a SHADOW estimator. It reconstructs a pulse-rate candidate from the
v26 compact optical waveform (``whoop.records.decode_v26``) by autocorrelation.
It is NOT a heart-rate record, NOT beat intervals, and is never used by any
score. It exists so the Swift and Python decoders can be replayed against the
same raw frames and compared (cross-language parity), and so the on-device
estimator has a host-side reference for regression tests.

Evidence (LeonardSEO/wearable5.0, MIT, FINDINGS.md sections 11, 16 and 18):
heart rate from the reconstructed v26 waveform against R18 heart rate reached
r = 0.95-0.97 and MAE 1.0-1.4 bpm on accepted asleep bursts, while awake and
moving bursts fail (motion swamps the pulse). The acceptance gates below are
deliberately strict and provisional; a candidate is only emitted for a clean,
contiguous, morphology-passing, in-range 8-second window.

Pure standard library only; no BLE, no clock, no Calendar. Deterministic given
the input records, so it is unit-testable against synthetic waveforms and the
real capture fixture in ``tests/test_records.py``. Self-contained: it does not
import any other research module so it can merge independently.
"""

from __future__ import annotations

import math
from dataclasses import dataclass

from .records import V26Waveform

# The pulse estimator only runs on the 25 Hz, 25-sample-per-record shape. The
# 50 Hz configuration cannot be stitched on a one-second time grid.
PULSE_SAMPLE_RATE_HZ = 25
SAMPLES_PER_RECORD = 25
# 8 seconds of 25 Hz waveform; the autocorrelation needs several full periods.
WINDOW_SAMPLES = 200
# Autocorrelation lag range in samples: 6..51 -> 250..29 bpm at 25 Hz.
MIN_LAG = 6
MAX_LAG = 51
# A record-boundary discontinuity is rejected rather than read as a beat. The
# continuity ratio is per-seam / per-within mean absolute change; the Swift gate
# boundary/7 <= 3*within/192 is exactly ratio <= 3.
BOUNDARY_CHANGE_BUDGET = 3.0
# Minimum normalized autocorrelation peak to consider the window periodic.
MIN_PERIODICITY = 0.7
# A chosen peak must be within this fraction of the strongest peak.
PEAK_SELECTION_FRACTION = 0.9

# 24-bit optical ADC rails; a code on a rail is ambiguous/clipped.
ADC_MIN = -524288
ADC_MAX = 524287


def _continuity_ratio(samples: list[float], record_len: int = SAMPLES_PER_RECORD) -> float | None:
    """Per-seam vs per-within mean absolute change.

    Small ratio => record seams are no rougher than the signal itself (ordered,
    contiguous records). Large ratio => shuffled/misordered records. Returns
    ``None`` when there is no within-record motion to compare against. This is
    the normalized form of the Swift V26PulseEvidence boundary gate.
    """
    boundary = within = 0.0
    n_boundary = n_within = 0
    for i in range(1, len(samples)):
        change = abs(samples[i] - samples[i - 1])
        if i % record_len == 0:
            boundary += change
            n_boundary += 1
        else:
            within += change
            n_within += 1
    if within <= 0 or n_boundary == 0 or n_within == 0:
        return None
    return (boundary / n_boundary) / (within / n_within)


@dataclass(frozen=True)
class V26PulseCandidate:
    """One accepted pulse-rate candidate from a clean v26 window."""

    unix: int
    bpm: float
    correlation: float


class V26PulseEvidence:
    """Streaming pulse-rate candidate accumulator over v26 records.

    Mirrors Swift ``V26PulseEvidence``: ingest decoded ``V26Waveform`` records
    in time order; ``candidate`` holds the latest accepted candidate (or None).
    A rejected or discontinuous record resets the window so a stale candidate is
    never carried across a gap.
    """

    def __init__(self) -> None:
        self._previous: V26Waveform | None = None
        self._waveform: list[float] = []
        self.candidate: V26PulseCandidate | None = None

    def _reset(self) -> None:
        self._previous = None
        self._waveform = []
        self.candidate = None

    @staticmethod
    def _usable(record: V26Waveform) -> bool:
        if record.header.ppg_sample_rate_hz != PULSE_SAMPLE_RATE_HZ:
            return False
        if record.saturated or len(record.samples) != SAMPLES_PER_RECORD:
            return False
        if record.morphology_pass != 1:
            return False
        for code in record.samples:
            if code == ADC_MIN or code == ADC_MAX:
                return False
            if not ADC_MIN <= code <= ADC_MAX:
                return False
        return True

    def ingest(self, record: V26Waveform) -> None:
        if self._previous is not None and record.unix <= self._previous.unix:
            return
        if not self._usable(record):
            self._reset()
            return
        if self._previous is not None:
            previous = self._previous
            if (
                record.unix != previous.unix + 1
                or record.header.record_index != (previous.header.record_index + 1) & 0xFFFFFFFF
                or record.header.subsec_q15 != previous.header.subsec_q15
                # A raw burst/state transition breaks optical continuity,
                # even when record indices and timestamps are consecutive.
                or record.burst_seq != previous.burst_seq
                or record.channel_state != previous.channel_state
            ):
                self._waveform = []
                self.candidate = None
        self._previous = record
        self._waveform.extend(float(code) for code in record.samples)
        if len(self._waveform) > WINDOW_SAMPLES:
            del self._waveform[: len(self._waveform) - WINDOW_SAMPLES]
        if len(self._waveform) != WINDOW_SAMPLES:
            return

        ratio = _continuity_ratio(self._waveform, record_len=SAMPLES_PER_RECORD)
        if ratio is None or ratio > BOUNDARY_CHANGE_BUDGET:
            self.candidate = None
            return

        mean = sum(self._waveform) / WINDOW_SAMPLES
        mid = (WINDOW_SAMPLES - 1) / 2.0
        xy = 0.0
        xx = 0.0
        for i, value in enumerate(self._waveform):
            x = i - mid
            xy += x * (value - mean)
            xx += x * x
        slope = xy / xx if xx else 0.0
        centered = [value - mean - slope * (i - mid) for i, value in enumerate(self._waveform)]

        values: list[float] = []
        for lag in range(MIN_LAG, MAX_LAG + 1):
            dot = 0.0
            a = 0.0
            b = 0.0
            for j in range(lag, len(centered)):
                x = centered[j]
                y = centered[j - lag]
                dot += x * y
                a += x * x
                b += y * y
            values.append(dot / math.sqrt(a * b) if a > 0 and b > 0 else 0.0)

        strongest = max(values)
        if strongest < MIN_PERIODICITY:
            self.candidate = None
            return
        chosen: int | None = None
        for i in range(1, len(values) - 1):
            if (
                values[i] >= PEAK_SELECTION_FRACTION * strongest
                and values[i] >= MIN_PERIODICITY
                and values[i] > values[i - 1]
                and values[i] >= values[i + 1]
            ):
                chosen = i
                break
        if chosen is None:
            self.candidate = None
            return
        self.candidate = V26PulseCandidate(
            unix=record.unix,
            bpm=1500.0 / (MIN_LAG + chosen),
            correlation=values[chosen],
        )


def pulse_candidates(records: list[V26Waveform]) -> list[V26PulseCandidate]:
    """Replay an ordered record list and return every accepted candidate.

    Convenience wrapper for tests and offline replay; production callers that
    stream records should use ``V26PulseEvidence.ingest`` directly.
    """
    evidence = V26PulseEvidence()
    out: list[V26PulseCandidate] = []
    for record in records:
        evidence.ingest(record)
        if evidence.candidate is not None and (not out or out[-1] != evidence.candidate):
            out.append(evidence.candidate)
    return out