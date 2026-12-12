"""Research-only WHOOP MG R17 (filtered ECG / "Labrador") diagnostics.

This module is a passive, evidence-backed decoder plus *independent* signal
diagnostics. It never promotes a value to production HRV, RHR or Recovery.

Verified packet layout (OpenStrap ``protocol/lib/src/labrador.dart``, checked on
a WHOOP MG, firmware 50.41.1.0). Offsets are INNER-relative:

    inner[0]      packet type (43 = 0x2B live, 47 = 0x2F stored)
    inner[1]      data revision (17)
    inner[2]      header secondary (0x80 on the first all-zero boundary packet)
    inner[3:7]    sequence u32 LE
    inner[7:11]   strap seconds u32 LE
    inner[11:13]  sub-seconds u16 LE (1/32768 s)
    inner[13]     signal quality
    inner[14]     flags (S2 state / presence)
    inner[15]     HeartKey result code
    inner[16]     S2 state (2 = terminal)
    inner[17]     progress (100 = terminal, 255 = invalid/abort)
    inner[18]     unreadable-reason mask
    inner[19]     average HR (final/stored)
    inner[20]     live HR (current)
    inner[21:23]  variability raw u16 LE (0xFFFF = unavailable)
    inner[23]     reserved
    inner[24:26]  sample count u16 LE (<= 100)
    inner[26:...] samples, signed i16 LE, 100 Hz input-referred microvolts

UNRESOLVED (do not fabricate):
  * The physiological unit of ``variability_raw``. OpenStrap documents it as
    "twice the RMS successive difference over 30 callback values, computed on
    the strap"; the callback unit is unresolved. ``variability_candidate_*``
    below test that documented relationship on synthetic frames only and are
    NOT validated against a physical WHOOP HRV display.
  * The 5.80.2 ``heartKeyHRV`` byte offset (Swift parser is inlined/stripped in
    the Ghidra dump); no paired R17 capture is available in this workspace.
"""

from __future__ import annotations

import math
import struct
from dataclasses import dataclass, field

PACKET_TYPE_REALTIME_RAW = 0x2B  # 43, live foreground ECG
PACKET_TYPE_HISTORICAL = 0x2F  # 47, stored R17
REVISION = 17
FIXED_LEN = 26
MAX_SAMPLES = 100
VARIABILITY_UNAVAILABLE = 0xFFFF
SAMPLE_RATE_HZ = 100

# Documented (OpenStrap) candidate: variability_raw ~= 2 * RMSSD(30 samples).
CANDIDATE_WINDOW = 30
CANDIDATE_SCALE = 2.0


@dataclass(frozen=True)
class R17Status:
    quality: int
    flags_raw: int
    result: int
    s2_state: int
    progress: int
    unreadable_raw: int
    average_hr: int
    live_hr: int
    variability_raw: int | None
    reserved: int

    @property
    def presence(self) -> bool:
        return (self.flags_raw & 0x08) != 0

    @property
    def is_terminal(self) -> bool:
        return self.progress == 100 or self.s2_state == 2

    @property
    def is_invalid(self) -> bool:
        return self.progress == 255

    @property
    def unreadable_reasons(self) -> list[str]:
        r = self.unreadable_raw
        reasons = [
            name
            for bit, name in (
                (0x01, "low_amplitude"),
                (0x02, "significant_noise"),
                (0x04, "unstable_signal"),
                (0x08, "not_enough_data"),
            )
            if r & bit
        ]
        if r & ~0x0F:
            reasons.append(f"unknown_bits_0x{r & ~0x0F:02x}")
        return reasons


@dataclass(frozen=True)
class R17Packet:
    packet_type: int
    header_secondary: int
    sequence: int
    strap_seconds: int
    subseconds: int
    status: R17Status
    sample_count: int
    samples: tuple[int, ...]
    tail: bytes

    @property
    def is_live(self) -> bool:
        return self.packet_type == PACKET_TYPE_REALTIME_RAW

    @property
    def strap_time(self) -> float:
        return self.strap_seconds + self.subseconds / 32768.0


def parse_r17(inner: bytes, *, allow_stored: bool = False) -> R17Packet | None:
    """Parse an R17 inner packet. Returns None unless it is a type-43 (or, with
    ``allow_stored``, type-47) revision-17 packet whose declared sample block
    fits. CRC validity is the caller's responsibility."""
    if len(inner) < FIXED_LEN:
        return None
    pt = inner[0]
    if pt != PACKET_TYPE_REALTIME_RAW and not (allow_stored and pt == PACKET_TYPE_HISTORICAL):
        return None
    if inner[1] != REVISION:
        return None
    count = struct.unpack_from("<H", inner, 24)[0]
    if count > MAX_SAMPLES:
        return None
    end = FIXED_LEN + 2 * count
    if len(inner) < end:
        return None
    samples = tuple(struct.unpack_from(f"<{count}h", inner, FIXED_LEN)) if count else ()
    variability = struct.unpack_from("<H", inner, 21)[0]
    status = R17Status(
        quality=inner[13],
        flags_raw=inner[14],
        result=inner[15],
        s2_state=inner[16],
        progress=inner[17],
        unreadable_raw=inner[18],
        average_hr=inner[19],
        live_hr=inner[20],
        variability_raw=None if variability == VARIABILITY_UNAVAILABLE else variability,
        reserved=inner[23],
    )
    return R17Packet(
        packet_type=pt,
        header_secondary=inner[2],
        sequence=struct.unpack_from("<I", inner, 3)[0],
        strap_seconds=struct.unpack_from("<I", inner, 7)[0],
        subseconds=struct.unpack_from("<H", inner, 11)[0],
        status=status,
        sample_count=count,
        samples=samples,
        tail=bytes(inner[end:]),
    )


def r17_ecg_quality(packet: R17Packet) -> dict:
    """Research-only ECG signal availability; never a clinical ECG/HRV verdict.

    A CRC-valid packet can contain only a header and zero samples. Such packets
    must not be treated as measured ECG or as zero-millisecond HRV. Native
    variability has unknown units even when present.
    """
    if packet.sample_count == 0:
        reason = "no_ecg_samples"
    elif packet.status.is_invalid:
        reason = "invalid_ecg_status"
    elif packet.status.unreadable_raw:
        reason = "unreadable_ecg_status"
    elif all(value == packet.samples[0] for value in packet.samples):
        # A nonzero constant ADC level is also flatline; one sample
        # cannot establish variation. Preserve every declared sample.
        reason = "flatline_ecg_samples"
    else:
        reason = "signal_present_unvalidated"
    return {
        "has_usable_waveform_candidate": reason == "signal_present_unvalidated",
        "reason": reason,
        "sample_count": packet.sample_count,
        "quality_raw": packet.status.quality,
        "progress": packet.status.progress,
        "unreadable_reasons": packet.status.unreadable_reasons,
        "native_variability_raw": packet.status.variability_raw,
        "native_variability_unit_verified": False,
        "hrv_rmssd_ms": None,
    }


def rms_successive_difference(samples: list[int] | tuple[int, ...]) -> float | None:
    """RMS of successive sample differences (the OpenStrap candidate basis).

    This is the RMS successive difference of the raw ECG sample stream, NOT the
    RMSSD of R-R intervals. Returns None for fewer than two samples.
    """
    if len(samples) < 2:
        return None
    acc = 0.0
    for i in range(1, len(samples)):
        d = samples[i] - samples[i - 1]
        acc += d * d
    return math.sqrt(acc / (len(samples) - 1))


def rmssd_of_rr(rr_ms: list[int] | tuple[int, ...]) -> float | None:
    """Standard RMSSD (ms) from an R-R interval sequence. Research helper for
    when beat intervals are available; not derived from R17 voltage here."""
    if len(rr_ms) < 2:
        return None
    acc = 0.0
    for i in range(1, len(rr_ms)):
        d = rr_ms[i] - rr_ms[i - 1]
        acc += d * d
    return math.sqrt(acc / (len(rr_ms) - 1))


@dataclass(frozen=True)
class VariabilityCandidate:
    """Research-only comparison of ``variability_raw`` against the documented
    ``2 * RMS successive difference over 30 samples`` candidate.

    ``matches`` is True only when the raw word equals the rounded candidate.
    A non-match does NOT mean the word is wrong — the unit/window are unresolved.
    """

    variability_raw: int | None
    window: int
    candidate_value: float | None
    matches: bool
    note: str = "unresolved unit; not a validated WHOOP HRV value"


def variability_candidate(
    packet: R17Packet, *, window: int = CANDIDATE_WINDOW,
    scale: float = CANDIDATE_SCALE,
) -> VariabilityCandidate:
    """Match the native research comparator, not a physiological HRV formula."""
    raw = packet.status.variability_raw
    if window < 2 or not math.isfinite(scale) or scale <= 0:
        return VariabilityCandidate(raw, 0, None, False)
    tail = packet.samples[-window:]
    rsd = rms_successive_difference(tail)
    if raw is None or len(tail) != window or rsd is None:
        return VariabilityCandidate(raw, len(tail), None, False)
    candidate = scale * rsd
    # Swift rounds to nearest, ties away from zero. Python round() is
    # ties-to-even. Candidate is nonnegative; avoid adding 0.5 before floor
    # because that can round an adjacent representable value to the tie.
    if not math.isfinite(candidate):
        return VariabilityCandidate(raw, len(tail), None, False)
    whole = math.floor(candidate)
    rounded = whole + int(candidate - whole >= 0.5)
    return VariabilityCandidate(raw, len(tail), candidate, rounded == raw)


def build_r17_inner(
    *,
    samples: list[int],
    packet_type: int = PACKET_TYPE_REALTIME_RAW,
    sequence: int = 0,
    strap_seconds: int = 1_780_000_000,
    subseconds: int = 0,
    quality: int = 1,
    flags: int = 0x0A,
    result: int = 0,
    s2_state: int = 1,
    progress: int = 3,
    unreadable: int = 0,
    average_hr: int = 0,
    live_hr: int = 70,
    variability: int = VARIABILITY_UNAVAILABLE,
    reserved: int = 0,
    total_len: int = 228,
) -> bytes:
    """Encode a synthetic R17 inner packet (test fixture builder)."""
    if len(samples) > MAX_SAMPLES:
        raise ValueError("too many samples")
    inner = bytearray(total_len)
    inner[0] = packet_type
    inner[1] = REVISION
    struct.pack_into("<I", inner, 3, sequence & 0xFFFFFFFF)
    struct.pack_into("<I", inner, 7, strap_seconds & 0xFFFFFFFF)
    struct.pack_into("<H", inner, 11, subseconds & 0xFFFF)
    inner[13] = quality
    inner[14] = flags
    inner[15] = result
    inner[16] = s2_state
    inner[17] = progress
    inner[18] = unreadable
    inner[19] = average_hr
    inner[20] = live_hr
    struct.pack_into("<H", inner, 21, variability & 0xFFFF)
    inner[23] = reserved
    struct.pack_into("<H", inner, 24, len(samples))
    for i, s in enumerate(samples):
        struct.pack_into("<h", inner, FIXED_LEN + 2 * i, s)
    return bytes(inner)