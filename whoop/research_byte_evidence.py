"""Read-only WHOOP 5/MG wire evidence, never a physiological estimator.

References: NOOP PROTOCOL_SENSORS.md, PROTOCOL_TRANSPORT.md, issue #103.
Format-1 paths require the existing length and CRC validator. Format-2 has a separate CRC-checked envelope candidate from static binary evidence.
The older prefix recognizer alone still does not validate a frame. Neither path
establishes physical capture, session negotiation, or production routing.
No BLE writes or activation.
"""
from __future__ import annotations

import math
import struct
from dataclasses import dataclass

from .crc import crc16_modbus, crc32
from .framing import parse_frame


def _u16(data: bytes, offset: int) -> int:
    return int.from_bytes(data[offset:offset + 2], "little")


def _u32(data: bytes, offset: int) -> int:
    return int.from_bytes(data[offset:offset + 4], "little")


@dataclass(frozen=True)
class V18WireEvidence:
    raw_frame: bytes
    cardiac_flags_raw: int
    hr_quality_raw: int
    alternate_hr_raw: int
    rr_adjacent_word_raw: int
    status_words_raw: tuple[int, int, int]
    optical_baseline_bytes: bytes
    optical_baseline_u16_candidate: int
    optical_channel_bytes: bytes
    optical_invalid_channels: tuple[bool, bool]
    unknown_float_bits: int
    unknown_finite_float: float | None

    # The raw_frame has already passed the exact 124-byte wire and CRC checks.
    # These are independent observations, not substitutes for decoder values.
    @property
    def packed_cardiac_state_word_raw(self) -> int:
        return _u16(self.raw_frame, 8 + 26)

    @property
    def mirrored_band_state_raw(self) -> int:
        return (self.packed_cardiac_state_word_raw >> 13) & 3

    @property
    def unmapped_cardiac_word_low13_raw(self) -> int:
        return self.packed_cardiac_state_word_raw & 0x1FFF

    @property
    def cardiac_word_high_bit_raw(self) -> int:
        return (self.packed_cardiac_state_word_raw >> 15) & 1

    @property
    def cardiac_byte24_bit6_raw(self) -> int:
        return (self.raw_frame[8 + 24] >> 6) & 1

    @property
    def cardiac_contact_bit_copy_raw(self) -> int:
        return self.cardiac_flags_raw & 1

    @property
    def band_contact_bit_raw(self) -> int:
        return self.raw_frame[8 + 73] & 1

    @property
    def cardiac_contact_bit_matches_band(self) -> bool:
        return self.cardiac_contact_bit_copy_raw == self.band_contact_bit_raw

    @property
    def cardiac_state_bits_match_band(self) -> bool:
        return self.mirrored_band_state_raw == ((self.raw_frame[8 + 73] >> 4) & 3)

    @property
    def paired_optical_baseline_zero(self) -> bool:
        return self.optical_baseline_bytes == b"\x00\x00"

    @property
    def paired_optical_sentinel128(self) -> bool:
        return self.optical_invalid_channels == (True, True)

    @property
    def auxiliary_byte32_raw(self) -> int:
        """Unqualified byte with a corpus RR-availability association."""
        return self.raw_frame[8 + 32]

    @property
    def optical_adjacent_byte97_raw(self) -> int:
        """Unqualified optical-adjacent byte; not a quality threshold."""
        return self.raw_frame[8 + 97]

    @property
    def source_selection_bit(self) -> bool:
        return bool(self.hr_quality_raw & 0x10)

    @property
    def hold_state_bit(self) -> bool:
        return bool(self.hr_quality_raw & 0x20)


def v18_wire_evidence(frame: bytes) -> V18WireEvidence | None:
    if len(frame) != 124 or parse_frame(frame) is None or frame[8:10] != b"\x2f\x12":
        return None
    f = struct.unpack_from("<f", frame, 113)[0]
    return V18WireEvidence(
        bytes(frame), frame[33], frame[36], frame[37], _u16(frame, 38),
        tuple(_u16(frame, i) for i in (75, 77, 79)),
        frame[106:108], _u16(frame, 106), frame[108:110],
        (frame[108] == 128, frame[109] == 128),
        _u32(frame, 113), f if math.isfinite(f) else None,
    )


# Retained legacy-app static evidence, matched to the existing Swift
# Gen5R10RawCandidate shape hypothesis. No matching physical Gen5 frame
# is established. Do not infer timing, scaling, or active sample counts.
@dataclass(frozen=True)
class R10WireCandidate:
    raw_frame: bytes
    raw_inner: bytes
    packet_type: int
    timestamp_raw: int
    subsecond_raw: int
    heart_rate_raw: int
    accelerometer_raw: tuple[tuple[int, ...], ...]
    gyroscope_raw: tuple[tuple[int, ...], ...]


def r10_wire_candidate(frame: bytes) -> R10WireCandidate | None:
    """Research-only exact-size, CRC-checked candidate, not a Gen4 decoder.

    All offsets are inner-relative to the existing 1932-byte candidate.
    Keep the complete original frame including all unmapped bytes. Do not
    treat a matching envelope as independent verification of field meaning.
    """
    inner = parse_frame(frame)
    if inner is None or len(inner) != 1932:
        return None
    if inner[0] not in (0x28, 0x2B) or inner[1] != 10:
        return None
    return R10WireCandidate(
        bytes(frame), bytes(inner), inner[0], _u32(inner, 7),
        _u16(inner, 11), inner[17],
        tuple(struct.unpack_from("<100h", inner, p) for p in (85, 285, 485)),
        tuple(struct.unpack_from("<100h", inner, p) for p in (688, 888, 1088)),
    )


@dataclass(frozen=True)
class V22MetadataEvidence:
    raw_frame: bytes
    channel_id_raw: int
    packed_word_raw: int
    group_raw: int
    bit2_raw: int
    bit3_raw: int
    bits4_5_raw: int
    bits6_7_raw: int
    bits8_11_raw: int
    upper_nibble_raw: int
    flag_raw: int
    opaque_tail: bytes

    @property
    def expected_group(self) -> int:
        return (0, 0, 0, 1, 1, 2)[self.channel_id_raw]


def v22_metadata_evidence(frame: bytes) -> V22MetadataEvidence | None:
    if len(frame) != 188 or parse_frame(frame) is None or frame[8:10] != b"\x2f\x16":
        return None
    if frame[21:23] != b"\x09\x00" or frame[141] > 5:
        return None
    w = _u16(frame, 137)
    return V22MetadataEvidence(
        bytes(frame), frame[141], w, w & 3, (w >> 2) & 1, (w >> 3) & 1,
        (w >> 4) & 3, (w >> 6) & 3, (w >> 8) & 15, (w >> 12) & 15,
        frame[139], frame[142:184],
    )


@dataclass(frozen=True)
class DedicatedIMUSpanCandidate:
    raw_frame: bytes
    packet_type: int
    accel_count: int
    gyro_count: int
    axis_words_raw: tuple[tuple[int, ...], ...]
    opaque_suffix: bytes


def dedicated_imu_span_candidate(frame: bytes) -> DedicatedIMUSpanCandidate | None:
    # Candidate format-1 boundary only; no hardware-validated stream yet.
    if len(frame) < 32 or parse_frame(frame) is None or frame[8] not in (51, 52):
        return None
    a, g = _u16(frame, 24), _u16(frame, 26)
    end = 28 + 6 * a + 6 * g
    if end > len(frame) - 4:
        return None
    cursor = 28
    axes = []
    for count in (a, a, a, g, g, g):
        axes.append(tuple(_u16(frame, i) for i in range(cursor, cursor + 2 * count, 2)))
        cursor += 2 * count
    return DedicatedIMUSpanCandidate(bytes(frame), frame[8], a, g, tuple(axes), frame[end:-4])


@dataclass(frozen=True)
class Format2ReplyPrefixCandidate:
    raw_capture: bytes
    seconds_raw: int
    fractional_ticks_raw: int
    generated_sequence_raw: int
    command_raw: int
    originating_sequence_raw: int
    result_raw: int
    unverified_remainder: bytes


def format2_reply_prefix_candidate(data: bytes) -> Format2ReplyPrefixCandidate | None:
    """Recognize a documented prefix, not a validated wire frame.

    The remainder may contain payload, padding or trailer. Never route the
    result as a command acknowledgement or infer session availability.
    """
    if not 40 <= len(data) <= 255 or data[:2] != b"\xaa\x02":
        return None
    if data[8:10] != b"\x40\x01" or data[25:28] != b"\x08\x00\x01":
        return None
    if data[34] != 3 or data[39] != 1:
        return None
    return Format2ReplyPrefixCandidate(
        bytes(data), _u32(data, 11), _u16(data, 15), _u32(data, 17),
        _u16(data, 28), _u32(data, 30), _u32(data, 35), data[40:],
    )

# Independent static evidence: WHOOP 5.83.0 build 805928.
# Input is an explicitly identified parser body, not an inferred wire position.
@dataclass(frozen=True)
class R11OpticalChannelEvidence:
    flags: int
    sample_count_raw: int
    led_a_source: int
    led_a_raw: int
    led_b_source: int
    led_b_raw: int
    led_c_source: int
    led_c_raw: int
    pd_a_phase_source: int
    pd_a_range_raw: int
    pd_a_offset_raw: int
    pd_b_phase_source: int
    pd_b_range_raw: int
    pd_b_offset_raw: int
    pd_a_samples: tuple[int, ...]
    pd_b_samples: tuple[int, ...]


@dataclass(frozen=True)
class R11BodyEvidence:
    raw_body: bytes
    channels: tuple[R11OpticalChannelEvidence, ...]
    ambient_flags: int
    ambient_count_raw: int
    ambient_source: int
    ambient_range_raw: int
    ambient_offset_raw: int
    ambient_samples: tuple[int, ...]
    padding: bytes


def r11_body_evidence(body: bytes) -> R11BodyEvidence | None:
    """Offline fixed parser-body layout; caller must establish body identity.

    Preserve raw count, all 50 positions per array, and padding. Do not infer
    active samples, frequency, wavelength, calibration, or Gen5 routing.
    """
    if not 1909 <= len(body) <= 1912 or any(body[1909:]):
        return None
    channels = []
    for base in (0, 425, 850, 1275):
        fields = struct.unpack_from("<BBBH B H B H B I h B I h", body, base)
        channels.append(R11OpticalChannelEvidence(
            *fields, struct.unpack_from("<50i", body, base + 25),
            struct.unpack_from("<50i", body, base + 225),
        ))
    ambient = struct.unpack_from("<BBBIh", body, 1700)
    return R11BodyEvidence(
        bytes(body), tuple(channels), *ambient,
        struct.unpack_from("<50i", body, 1709), bytes(body[1909:]),
    )


@dataclass(frozen=True)
class Format2EnvelopeEvidence:
    raw_frame: bytes
    destination_raw: int
    source_raw: int
    payload: bytes
    category_selector_raw: int
    payload_crc: int


def format2_envelope_evidence(data: bytes) -> Format2EnvelopeEvidence | None:
    """Offline envelope integrity only, not a category parser or ACK.

    Static parser reads selector at frame 9, payload beginning at 8, trailer
    at len-4. Check complete length and both CRCs. No claim that a valid
    envelope implies an accepted category or firmware negotiation.
    """
    if len(data) < 14 or data[:2] != b"\xaa\x02":
        return None
    declared = _u16(data, 2)
    if declared != len(data) - 8:
        return None
    if crc16_modbus(data[:6]) != _u16(data, 6):
        return None
    checksum = _u32(data, len(data) - 4)
    payload = bytes(data[8:-4])
    if crc32(payload) != checksum:
        return None
    return Format2EnvelopeEvidence(
        bytes(data), data[4], data[5], payload, payload[1], checksum,
    )


@dataclass(frozen=True)
class R22VariantEvidence:
    raw_frame: bytes
    version_raw: int
    subversion_raw: int
    opaque_body: bytes


def r22_variant_evidence(frame: bytes) -> R22VariantEvidence | None:
    """Retain the known 188-byte R22 wrapper without guessing variant schemas.

    The first two body bytes identify the emitted version/subversion. All
    remaining 161 bytes remain opaque here, including for v8 or future variants.
    This function does not coerce v8 to v9 or enable a device feature flag.
    """
    if len(frame) != 188 or frame[8:10] != b"\x2f\x16":
        return None
    if parse_frame(frame) is None:
        return None
    return R22VariantEvidence(bytes(frame), frame[21], frame[22], bytes(frame[23:-4]))

@dataclass(frozen=True)
class SensorWireIdentityEvidence:
    raw_frame: bytes
    packet_type_raw: int
    selector_raw: int
    inner: bytes
    r22_variant_raw: tuple[int, int] | None

    @property
    def layout_key(self) -> tuple[int, int, int, tuple[int, int] | None]:
        return (self.packet_type_raw, self.selector_raw, len(self.inner),
                self.r22_variant_raw)


def sensor_wire_identity_evidence(frame: bytes) -> SensorWireIdentityEvidence | None:
    """CRC-verified opaque sensor evidence independent of revision allowlists.

    Accept only complete format-1 frames with a historical/raw packet type.
    The second byte is kept as a raw selector; no timestamp, count, physical
    field, revision alias or semantic decoder is assumed for unfamiliar types.
    Exact R22 historical wrappers retain emitted variant identity. This is an
    offline evidence object, not a durable archive write, decoding success,
    permission to ACK history, or proof of hardware emission.
    """
    inner = parse_frame(frame)
    if inner is None or len(inner) < 2 or inner[0] not in (0x2F, 0x2B):
        return None
    variant = ((inner[13], inner[14])
               if len(inner) == 176 and inner[:2] == b"\x2f\x16"
               else None)
    return SensorWireIdentityEvidence(bytes(frame), inner[0], inner[1],
                                      bytes(inner), variant)
