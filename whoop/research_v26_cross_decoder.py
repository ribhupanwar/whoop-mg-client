"""Canonical R26 wire/inner parity and synthetic waveform diagnostics.

The inner and complete wire are the same record, not competing 24/25-sample
layouts. Require actual CRC validation and identical payload bytes. Compare
two readers' reconstructed prefix and metadata. This proves reader parity,
not independent physiological accuracy. Synthetic signal tests remain
separate from physical validation.
"""

from __future__ import annotations

import math
import struct
from dataclasses import dataclass

from whoop.records import (
    ANCHOR_BITS,
    DELTA_RAILS,
    V26,
    V26_ACCEL_OFFSET,
    V26_ANCHOR_OFFSET,
    V26_CHANNEL_STATE_OFFSET,
    V26_DELTA_COUNT,
    V26_DELTA_OFFSET,
    V26_INNER_LEN,
    V26_MORPHOLOGY_OFFSET,
    V26_SAMPLE_COUNT,
    decode_v26,
)
from whoop.research_noop_v26 import parse_v26_wire

# Canonical wire parser uses literal full-frame offsets independently.
_PPG_RATE_HZ = 25
_ANCHOR_MIN = -(1 << (ANCHOR_BITS - 1))
_ANCHOR_MAX = (1 << (ANCHOR_BITS - 1)) - 1


@dataclass(frozen=True)
class CrossDecodeResult:
    strap_sample_count: int
    wire_sample_count: int
    anchor: int
    raw_deltas_match: bool
    reconstruction_matches: bool
    metadata_matches: bool
    ambiguity_matches: bool


def _encode_anchor(value: int) -> bytes:
    if not _ANCHOR_MIN <= value <= _ANCHOR_MAX:
        raise ValueError(f"anchor {value} outside signed {ANCHOR_BITS}-bit range")
    return struct.pack("<I", value & 0xFFFFF)


def build_inner_v26(
    samples: list[int],
    *,
    unix: int,
    record_index: int,
    flags: int = 0x80,
    pip_state: int = 0,
    accel_delta_g: float = 0.0,
    channel_state: int = 0,
    morphology: int = 1,
) -> bytes:
    """Encode 25 absolute samples into a STRAP 76-byte inner v26 record.

    ``samples[0]`` becomes the 20-bit anchor; consecutive differences become the
    24 int16 deltas. This is the inverse of ``decode_v26`` for in-range input.
    """
    if len(samples) != V26_SAMPLE_COUNT:
        raise ValueError(f"expected {V26_SAMPLE_COUNT} samples, got {len(samples)}")
    inner = bytearray(V26_INNER_LEN)
    inner[0] = 0x2F
    inner[1] = V26
    inner[2] = flags
    struct.pack_into("<I", inner, 3, record_index & 0xFFFFFFFF)
    struct.pack_into("<I", inner, 7, unix & 0xFFFFFFFF)
    struct.pack_into("<H", inner, 11, 0)  # subsec Q15
    inner[V26_ANCHOR_OFFSET : V26_ANCHOR_OFFSET + 4] = _encode_anchor(samples[0])
    for i in range(V26_DELTA_COUNT):
        delta = samples[i + 1] - samples[i]
        if delta not in DELTA_RAILS and not (-0x8000 <= delta <= 0x7FFF):
            raise ValueError(f"delta {delta} does not fit int16")
        struct.pack_into("<h", inner, V26_DELTA_OFFSET + 2 * i, delta)
    struct.pack_into("<f", inner, V26_ACCEL_OFFSET, accel_delta_g)
    struct.pack_into("<H", inner, V26_CHANNEL_STATE_OFFSET, channel_state & 0xFFFF)
    inner[V26_MORPHOLOGY_OFFSET] = morphology & 0xFF
    return bytes(inner)


def cross_decode(inner: bytes, wire: bytes) -> CrossDecodeResult | None:
    """Compare the same CRC-verified record using inner and wire readers."""
    parsed = parse_v26_wire(wire)
    if parsed is None or parsed.inner != inner:
        return None
    strap = decode_v26(inner)
    if strap is None:
        return None
    return CrossDecodeResult(
        strap_sample_count=len(strap.samples),
        wire_sample_count=len(parsed.samples),
        anchor=parsed.anchor,
        raw_deltas_match=parsed.deltas == struct.unpack_from("<24h", inner, 19),
        reconstruction_matches=tuple(strap.samples) == parsed.samples,
        metadata_matches=(
            strap.header.record_index == parsed.record_index
            and strap.header.unix == parsed.unix
            and strap.header.subsec_q15 == parsed.subsecond_raw
            and strap.burst_seq == parsed.burst_counter
            and strap.channel_state == parsed.optical_status_raw
            and strap.primary_flags_byte == parsed.band_state_raw
            and strap.morphology_pass == parsed.morphology_raw
            and strap.aligned_tail_byte == parsed.padding_raw
        ),
        ambiguity_matches=strap.saturated == (parsed.first_ambiguous_index is not None),
    )


def _autocorr_peak_bpm(samples: list[float], sample_rate_hz: int) -> float | None:
    """Independent autocorrelation peak-interval estimate (research only).

    Mirrors the lag search used by the Swift V26PulseEvidence shadow estimator:
    lags 6..51 at 25 Hz, detrended, strongest interior peak >= 0.7.
    """
    n = len(samples)
    if n < 60:
        return None
    mean = sum(samples) / n
    mid = (n - 1) / 2.0
    xy = xx = 0.0
    for i, v in enumerate(samples):
        x = i - mid
        xy += x * (v - mean)
        xx += x * x
    slope = xy / xx if xx else 0.0
    centered = [samples[i] - mean - slope * (i - mid) for i in range(n)]
    values: list[float] = []
    for lag in range(6, 52):
        dot = a = b = 0.0
        for j in range(lag, n):
            x = centered[j]
            y = centered[j - lag]
            dot += x * y
            a += x * x
            b += y * y
        values.append(dot / math.sqrt(a * b) if a > 0 and b > 0 else 0.0)
    strongest = max(values)
    if strongest < 0.7:
        return None
    chosen = None
    for i in range(1, len(values) - 1):
        if values[i] >= 0.9 * strongest and values[i] >= 0.7 and values[i] > values[i - 1] and values[i] >= values[i + 1]:
            chosen = i
            break
    if chosen is None:
        return None
    lag = 6 + chosen
    return 60.0 * sample_rate_hz / lag


def continuity_ratio(samples: list[float], record_len: int = V26_SAMPLE_COUNT) -> float | None:
    """Per-seam vs per-within mean absolute change.

    Small ratio => record seams are no rougher than the signal itself (ordered,
    contiguous records). Large ratio => shuffled/misordered records. This is the
    normalized form of the Swift V26PulseEvidence boundary gate
    (``boundary/7 <= 3*within/192``). Returns ``None`` when there is no
    within-record motion to compare against.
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


def synthetic_ppg_seconds(seconds: int, *, hr_bpm: float = 75.0, resp_bpm: float = 15.0) -> list[list[int]]:
    """Deterministic smooth PPG-like waveform chopped into 25-sample records.

    Sum of a cardiac and a respiratory sinusoid plus a slow baseline wander. The
    sampling is continuous across record boundaries, so ordered records stitch
    cleanly and shuffled records do not.
    """
    total = seconds * _PPG_RATE_HZ
    hr_hz = hr_bpm / 60.0
    resp_hz = resp_bpm / 60.0
    samples: list[int] = []
    for i in range(total):
        t = i / _PPG_RATE_HZ
        value = (
            900.0 * math.sin(2 * math.pi * hr_hz * t)
            + 220.0 * math.sin(2 * math.pi * resp_hz * t)
            + 60.0 * math.sin(2 * math.pi * 0.05 * t)
        )
        samples.append(int(round(value)))
    return [samples[i : i + V26_SAMPLE_COUNT] for i in range(0, total, V26_SAMPLE_COUNT)]


def encode_records(records: list[list[int]], *, start_unix: int = 1_780_000_000) -> list[bytes]:
    return [
        build_inner_v26(rec, unix=start_unix + i, record_index=i)
        for i, rec in enumerate(records)
    ]