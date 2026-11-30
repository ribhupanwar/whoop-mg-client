"""Deterministic cross-decoder comparison harness for the WHOOP 5 v26 optical
waveform (research-only).

Purpose
-------
Resolve the documented "24-versus-25 sample" disagreement with *identical* raw
frames instead of prose. The two decoders in this repository read two different
wire layouts and are NOT interchangeable:

  * STRAP 76-byte *inner* record  (``whoop.records.decode_v26``):
        one 20-bit absolute anchor + 24 int16 deltas  ->  25 samples.
  * NOOP 88-byte *wire* frame     (``whoop.research_noop_v26.parse_noop_v26_frame``):
        24 int16 samples at frame offset 27, no anchor -> 24 samples.

This harness encodes the *same* 24 deltas into both layouts and proves the only
difference is the STRAP anchor (25 = anchor + 24). It also exercises waveform
continuity, a peak-interval estimate and a shuffled-record negative control.

It never produces calibrated HR/SpO2 and never feeds either layout into the
other decoder. Requires caller-verified frames only.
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
from whoop.research_noop_v26 import parse_noop_v26_frame

# NOOP 88-byte wire layout (Samirad-code/noop-whoop, long-corpus correction).
NOOP_WIRE_LEN = 88
NOOP_FRAME_TYPE = 0xAA
NOOP_TYPE_BYTE = 47  # frame[8]
NOOP_VERSION_BYTE = 26  # frame[9]
NOOP_CHANNEL_OFFSET = 21
NOOP_UNIX_OFFSET = 15
NOOP_SAMPLES_OFFSET = 27
NOOP_COUNTER_OFFSET = 11

_PPG_RATE_HZ = 25
_ANCHOR_MIN = -(1 << (ANCHOR_BITS - 1))
_ANCHOR_MAX = (1 << (ANCHOR_BITS - 1)) - 1


@dataclass(frozen=True)
class CrossDecodeResult:
    strap_sample_count: int
    noop_sample_count: int
    anchor: int
    strap_deltas: tuple[int, ...]
    noop_samples: tuple[int, ...]
    deltas_match: bool
    reconstruction_matches_noop_plus_anchor: bool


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


def build_noop_wire(
    deltas: list[int],
    *,
    unix: int,
    channel: int,
    counter: int,
) -> bytes:
    """Encode the same 24 deltas into an 88-byte NOOP wire frame.

    The NOOP layout stores the 24 samples verbatim (no anchor), so the caller
    passes the delta block that the STRAP inner record carries.
    """
    if len(deltas) != V26_DELTA_COUNT:
        raise ValueError(f"expected {V26_DELTA_COUNT} deltas, got {len(deltas)}")
    frame = bytearray(NOOP_WIRE_LEN)
    frame[0] = NOOP_FRAME_TYPE
    frame[8] = NOOP_TYPE_BYTE
    frame[9] = NOOP_VERSION_BYTE
    frame[NOOP_COUNTER_OFFSET] = counter & 0xFF
    struct.pack_into("<I", frame, NOOP_UNIX_OFFSET, unix & 0xFFFFFFFF)
    frame[NOOP_CHANNEL_OFFSET] = channel & 0xFF
    struct.pack_into("<24h", frame, NOOP_SAMPLES_OFFSET, *deltas)
    return bytes(frame)


def cross_decode(inner: bytes, wire: bytes) -> CrossDecodeResult | None:
    """Decode identical content from both layouts and compare.

    Returns ``None`` if either layout rejects its frame. ``deltas_match`` is the
    core equivalence: the STRAP delta block equals the NOOP sample block. The
    25th STRAP sample is the anchor, which NOOP does not carry.
    """
    strap = decode_v26(inner)
    noop = parse_noop_v26_frame(wire, crc_validated=True)
    if strap is None or noop is None:
        return None
    strap_deltas = tuple(
        strap.samples[i + 1] - strap.samples[i] for i in range(len(strap.samples) - 1)
    )
    deltas_match = strap_deltas == tuple(noop.samples_raw)
    # Full reconstruction equivalence: anchor + cumulative(noop) == strap samples.
    acc = strap.samples[0]
    recon_ok = True
    for i, d in enumerate(noop.samples_raw):
        acc += d
        if acc != strap.samples[i + 1]:
            recon_ok = False
            break
    return CrossDecodeResult(
        strap_sample_count=len(strap.samples),
        noop_sample_count=len(noop.samples_raw),
        anchor=strap.samples[0],
        strap_deltas=strap_deltas,
        noop_samples=tuple(noop.samples_raw),
        deltas_match=deltas_match,
        reconstruction_matches_noop_plus_anchor=recon_ok,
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