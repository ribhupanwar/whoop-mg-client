"""WHOOP gen5 (5.0 / MG) historical record decoders.

Clean-room implementation from documented byte offsets. v18 is the per-second
biometric summary and the only gen5 record that becomes a 1 Hz sample. v26 is a
25 Hz optical waveform, decoded separately because it is not a per-second summary.
v21 is a 100 Hz six-axis IMU buffer; its layout is cross-project reverse
engineering that no capture from this device has confirmed yet. v18's last data
byte is a tri-mode SpO2 candidate; it is decoded but never treated as a validated
percentage.

Shared header, inner-relative:
  [0] packet type 0x2F   [1] hist_version   [2] flags
  [3:7] record_index u32 (monotonic, NOT unix)   [7:11] unix u32
  [11:13] sub-second u16, Q15 fraction (value / 32768)

flags bit 7 set => optical front end at 25 Hz, clear => 50 Hz.
"""

import math
import struct
from dataclasses import dataclass, field

V18 = 18
V18_INNER_LEN = 112
V18_MIN_READABLE = 109

V20 = 20
V20_INNER_LEN = 2128
V20_NUM_BLOCKS = 5
V20_BLOCK_LEN = 422
V20_BODY_START = 17  # leading per-channel flags; count at +1

V22 = 22
V22_INNER_LEN = 176
V22_KNOWN_TAGS = {1, 2, 3, 4, 5, 6}
V22_TAG_OFFSET = 13

V26 = 26
V26_INNER_LEN = 76
V26_SAMPLE_COUNT = 25
V26_DELTA_COUNT = V26_SAMPLE_COUNT - 1
V26_ANCHOR_OFFSET = 15
V26_DELTA_OFFSET = 19
V26_ACCEL_OFFSET = 67
V26_CHANNEL_STATE_OFFSET = 71
V26_MORPHOLOGY_OFFSET = 74

V21 = 21
V21_INNER_LEN = 1232
V21_MAX_SAMPLES = 100
V21_SAMPLE_RATE_HZ = 100
V21_ACCEL_COUNT_OFFSET = 16
V21_GYRO_COUNT_OFFSET = 622
V21_ACCEL_OFFSET = 20
V21_GYRO_OFFSET = 632
# Each axis owns a 200-byte block of int16 samples, so stride 2 within a block.
V21_AXIS_STRIDE_BYTES = 200
V21_ACCEL_G_PER_LSB = 1.0 / 4096.0
V21_GYRO_DPS_PER_LSB = 2000.0 / 32768.0

# A delta at either int16 rail means the true step overflowed the field.
DELTA_RAILS = (-32768, 32767)

ANCHOR_BITS = 20

# Physiological plausibility window for R-R intervals in milliseconds.
MIN_RR_MS = 200
MAX_RR_MS = 3000
MAX_RR_COUNT = 4  # v18 RR block capacity: 8 bytes (offsets 16..<24)

# HR outside this window is treated as absent, not as a reading.
MIN_HR = 25
MAX_HR = 230

# v18 inner[74] (frame byte 82) is a tri-mode SpO2 candidate, not a reading.
SPO2_CANDIDATE_MIN = 70
SPO2_CANDIDATE_MAX = 100
SPO2_SATURATED_BIT = 0x80

FULL_SCALE_G = 16.0


def _f32(inner: bytes, offset: int) -> float | None:
    if offset + 4 > len(inner):
        return None
    value = struct.unpack_from("<f", inner, offset)[0]
    return value if value == value and abs(value) != float("inf") else None


def _i16(inner: bytes, offset: int) -> int | None:
    if offset + 2 > len(inner):
        return None
    return struct.unpack_from("<h", inner, offset)[0]


def _u16(inner: bytes, offset: int) -> int | None:
    if offset + 2 > len(inner):
        return None
    return struct.unpack_from("<H", inner, offset)[0]


def _u32(inner: bytes, offset: int) -> int | None:
    if offset + 4 > len(inner):
        return None
    return struct.unpack_from("<I", inner, offset)[0]


@dataclass
class RecordHeader:
    version: int
    flags: int
    record_index: int
    unix: int
    subsec_q15: int

    @property
    def ppg_sample_rate_hz(self) -> int:
        return 25 if self.flags & 0x80 else 50

    @property
    def timestamp(self) -> float:
        return self.unix + self.subsec_q15 / 32768.0


def _header_fields(inner: bytes) -> RecordHeader:
    return RecordHeader(
        version=inner[1],
        flags=inner[2],
        record_index=_u32(inner, 3) or 0,
        unix=_u32(inner, 7) or 0,
        subsec_q15=_u16(inner, 11) or 0,
    )


def parse_header(inner: bytes) -> RecordHeader | None:
    if len(inner) < 13 or inner[0] != 0x2F:
        return None
    return _header_fields(inner)


@dataclass(frozen=True)
class V18OpticalStatusWord:
    raw: int

    @property
    def channel_index(self) -> int:
        return self.raw & 3

    @property
    def auxiliary_bits_raw(self) -> int:
        return (self.raw >> 2) & 3

    @property
    def agc_offset_index_raw(self) -> int:
        return (self.raw >> 4) & 15

    @property
    def writer_bits_4_to_5_raw(self) -> int:
        return (self.raw >> 4) & 3

    @property
    def writer_bits_6_to_7_raw(self) -> int:
        return (self.raw >> 6) & 3

    @property
    def led_current_index_raw(self) -> int:
        return (self.raw >> 8) & 15

    @property
    def saturation_bits_raw(self) -> int:
        return (self.raw >> 12) & 15

    @property
    def writer_non_reporting_pattern_compatible(self) -> bool:
        return self.channel_index <= 2 and (
            self.raw == (0x0C00 | self.channel_index) or self.raw == 0x0C06
        )


def _v18_optical_status_words(*words: int | None) -> tuple[V18OpticalStatusWord | None, ...]:
    return tuple(V18OpticalStatusWord(w) if isinstance(w, int) and 0 <= w <= 0xffff else None
                 for w in words)


def _v18_optical_saturated(words: tuple[V18OpticalStatusWord | None, ...]) -> bool | None:
    qualified = [w for index, w in enumerate(words)
                 if w is not None and index < 3 and w.channel_index == index]
    if any(w.saturation_bits_raw != 0 for w in qualified):
        return True
    if (len(words) == 3 and len(qualified) == 3
            and not any(w.writer_non_reporting_pattern_compatible for w in qualified)):
        return False
    return None


@dataclass(frozen=True)
class V18OpticalMeanQuantization:
    """Finite source bounds for truncate(clamp(source * 8, 0, 255)).

    Endpoints are censored; source units and calibration are unverified.
    """
    raw_code: int

    def __post_init__(self):
        if type(self.raw_code) is not int or not 0 <= self.raw_code <= 255:
            raise ValueError("invalid unsigned optical code")

    @property
    def source_lower_inclusive(self) -> float | None:
        return None if self.raw_code == 0 else self.raw_code / 8

    @property
    def source_upper_exclusive(self) -> float | None:
        return None if self.raw_code == 255 else (self.raw_code + 1) / 8


@dataclass
class V18Sample:
    header: RecordHeader
    heart_rate: int  # 0 means absent / off-skin, not bradycardia
    rr_intervals_ms: list[int] = field(default_factory=list)
    # True when declared RR count matches parsed count AND all unused padding bytes are zero.
    # False means padding contained non-zero bytes; RR intervals are preserved for analysis
    # but should be treated as lower confidence.
    rr_padding_valid: bool = True
    dynamic_accel_g: float | None = None
    gravity_g: tuple[float, float, float] | None = None
    step_motion_counter: int | None = None
    step_cadence: int | None = None
    activity_class: int | None = None
    skin_temp_c: float | None = None
    temp_aux1_c: float | None = None
    temp_aux2_c: float | None = None
    sleep_state_byte: int | None = None
    # Bits 4-5 of sleep_state_byte. The enum is NOT established: do not attach
    # stage names to these values until an overnight capture pins them down.
    sleep_state: int | None = None
    cardiac_flags: int | None = None
    # Diagnostic HR flags (inner[28]). In real physical WHOOP captures, bit 7 is unset (0)
    # for 100% of samples while valid RR is present. Never gate RR decoding on bit 7.
    hr_quality_flags: int | None = None
    spo2_candidate_raw: int | None = None
    # 70-100 = the band's own candidate percentage. Candidate only: cross-device
    # validation is split, so it never becomes a scored metric.
    spo2_candidate_pct: int | None = None
    # "absent" / "pct" / "saturated" / "diagnostic"; see decode_spo2_candidate.
    spo2_candidate_status: str | None = None
    # The band's own log-variance quality weight; lower is cleaner. Unlike the
    # accelerometer fields it has no physical bound, so only NaN/inf are dropped.
    signal_quality_log_variance: float | None = None
    # Legacy signed views of the optical diagnostic bytes.
    psnr_b: int | None = None
    psnr_a: int | None = None
    # Native respiratory rate in breaths per minute (inner[35]), where supported by band firmware.
    native_resp_rate_rpm: int | None = None
    heart_rate_alt: int | None = None
    status_word: int | None = None
    status_word_1: int | None = None
    status_word_2: int | None = None
    # Exact layout, not an interpretation of unknown values. Mirrors Swift.
    auxiliary_diagnostic_bytes: tuple[int, ...] | None = None

    def auxiliary_byte(self, offset: int) -> int | None:
        offsets = (24, 26, 27, 30, 31, 32, 53, 54, 56, 97, 98, 99)
        if self.auxiliary_diagnostic_bytes is None or offset not in offsets:
            return None
        return self.auxiliary_diagnostic_bytes[offsets.index(offset)]

    def _auxiliary_word(self, offset: int) -> int | None:
        lo, hi = self.auxiliary_byte(offset), self.auxiliary_byte(offset + 1)
        return None if lo is None or hi is None else lo | (hi << 8)

    @property
    def packed_cardiac_state_word_raw(self) -> int | None:
        return self._auxiliary_word(26)

    @property
    def mirrored_band_state_raw(self) -> int | None:
        word = self.packed_cardiac_state_word_raw
        return None if word is None else (word >> 13) & 3

    @property
    def unmapped_cardiac_word_low13_raw(self) -> int | None:
        word = self.packed_cardiac_state_word_raw
        return None if word is None else word & 0x1fff

    @property
    def cardiac_word_high_bit_raw(self) -> int | None:
        word = self.packed_cardiac_state_word_raw
        return None if word is None else (word >> 15) & 1

    @property
    def cardiac_byte24_bit6_raw(self) -> int | None:
        value = self.auxiliary_byte(24)
        return None if value is None else (value >> 6) & 1

    @staticmethod
    def _reference_word(*values: int | None) -> int | None:
        if len(values) != 4 or any(type(v) is not int or not 0 <= v <= 255 for v in values):
            return None
        return int.from_bytes(bytes(values), "little")

    @property
    def sigproc_status_word_raw(self) -> int | None:
        """Pinned reference serializer's inner[24:28], not inner[67:69]."""
        if self.auxiliary_diagnostic_bytes is None or len(self.auxiliary_diagnostic_bytes) != 12:
            return None
        return self._reference_word(self.auxiliary_byte(24), self.cardiac_flags,
                                    self.auxiliary_byte(26), self.auxiliary_byte(27))

    @property
    def sigproc_second_status_word_raw(self) -> int | None:
        if self.auxiliary_diagnostic_bytes is None or len(self.auxiliary_diagnostic_bytes) != 12:
            return None
        return self._reference_word(self.hr_quality_flags, self.heart_rate_alt,
                                    self.auxiliary_byte(30), self.auxiliary_byte(31))

    @property
    def sigproc_sleep_code_raw(self) -> int | None:
        word = self.sigproc_status_word_raw
        return None if word is None else (word >> 29) & 3

    @property
    def sigproc_signal_byte_raw(self) -> int | None:
        return self.auxiliary_byte(97) if self.auxiliary_diagnostic_bytes is not None and len(self.auxiliary_diagnostic_bytes) == 12 else None

    @property
    def quantized_optical_b_raw(self) -> int | None:
        return self.auxiliary_byte(98) if self.auxiliary_diagnostic_bytes is not None and len(self.auxiliary_diagnostic_bytes) == 12 else None

    @property
    def quantized_optical_a_raw(self) -> int | None:
        return self.auxiliary_byte(99) if self.auxiliary_diagnostic_bytes is not None and len(self.auxiliary_diagnostic_bytes) == 12 else None

    @property
    def spo2_reference_98_ambiguous(self) -> bool | None:
        """98 may be an estimate or fallback in 50.41.1.0; not a validity gate."""
        return None if self.spo2_candidate_raw is None else self.spo2_candidate_raw == 98

    @property
    def packed_auxiliary_status_word_raw(self) -> int | None:
        return self._auxiliary_word(30)

    @property
    def packed_rr_raw(self) -> int | None:
        """Legacy name; bytes 30/31 are not an RR interval."""
        return self.packed_auxiliary_status_word_raw

    @property
    def cardiac_status_raw(self) -> int | None:
        return self.auxiliary_byte(32)

    @property
    def alternate_step_counter_raw(self) -> int | None:
        return self._auxiliary_word(53)

    @property
    def step_override_candidate(self) -> bool | None:
        raw = self.auxiliary_byte(56)
        return {0: False, 0x10: True}.get(raw)

    @property
    def photodiode_mean_b_raw(self) -> int | None:
        return self.auxiliary_byte(98)

    @property
    def photodiode_mean_a_raw(self) -> int | None:
        return self.auxiliary_byte(99)

    @property
    def writer_mean_a_quantization(self) -> V18OpticalMeanQuantization | None:
        raw = self.photodiode_mean_a_raw
        return V18OpticalMeanQuantization(raw) if raw is not None else None

    @property
    def writer_mean_b_quantization(self) -> V18OpticalMeanQuantization | None:
        raw = self.photodiode_mean_b_raw
        return V18OpticalMeanQuantization(raw) if raw is not None else None

    @property
    def available_psnr_b(self) -> int | None:
        return None if self.psnr_b == -128 else self.psnr_b

    @property
    def available_psnr_a(self) -> int | None:
        return None if self.psnr_a == -128 else self.psnr_a

    @property
    def unix(self) -> int:
        return self.header.unix

    @property
    def optical_raw_b(self) -> int | None:
        """Unsigned optical diagnostic at inner offset 100 (frame offset 108)."""
        return None if self.psnr_b is None else self.psnr_b & 0xFF

    @property
    def optical_raw_a(self) -> int | None:
        """Unsigned optical diagnostic at inner offset 101 (frame offset 109)."""
        return None if self.psnr_a is None else self.psnr_a & 0xFF

    # The optical-source diagnostics below are non-destructive bitfield views of
    # the already-decoded inner[28] quality byte. They never move the decode
    # offset (validated on 32,663 real captures) and never gate RR/HR. They only
    # expose, for troubleshooting, which detector the band reported and a coarse
    # 4-bit quality counter. Semantics are inferred from OpenStrap/protocol and
    # require device validation before any clinical use.
    @property
    def step_counter(self) -> int | None:
        """Alias for step_motion_counter to match Swift V18Sample property naming."""
        return self.step_motion_counter

    @property
    def alternate_source_hold_bit(self) -> bool | None:
        return None if self.hr_quality_flags is None else bool(self.hr_quality_flags & 0x20)

    @property
    def quality_bit6_raw(self) -> int | None:
        return None if self.hr_quality_flags is None else (self.hr_quality_flags >> 6) & 1

    @property
    def additional_state_raw(self) -> int | None:
        return None if self.sleep_state_byte is None else (self.sleep_state_byte >> 6) & 3

    @property
    def step_source_provenance(self) -> str:
        """Provenance of R18 step_motion_counter from inner[56] & 0x10."""
        override = self.step_override_candidate
        if override is True:
            return "software_mlp"
        if override is False:
            return "hardware_edmp"
        return "unknown"

    @property
    def optical_quality_raw(self) -> int | None:
        """29-tree optical signal quality byte at inner[32] (0x000aeaec -> 0x000ad668)."""
        return self.auxiliary_byte(32)

    @property
    def spectral_peak_bin(self) -> int | None:
        """R18 inner[97] motion-harmonic FFT bin index in [0, 255] (0.732421875 cpm/bin)."""
        return self.auxiliary_byte(97)

    @property
    def spectral_peak_cpm(self) -> float | None:
        """Optical motion-harmonic cadence in cycles/min from inner[97] (None if 0/absent)."""
        bin_idx = self.spectral_peak_bin
        if bin_idx is None or bin_idx <= 0:
            return None
        return bin_idx * (25.0 / 2048.0) * 60.0

    @property
    def hardware_step_counter_candidate(self) -> int | None:
        override = self.step_override_candidate
        alternate = self.alternate_step_counter_raw
        if override is None or alternate is None:
            return None
        if override:
            return alternate
        return self.step_motion_counter if alternate == 0 else None

    @property
    def software_step_counter_candidate(self) -> int | None:
        return self.step_motion_counter if self.step_override_candidate is True else None

    @property
    def optical_status_words(self) -> tuple[V18OpticalStatusWord | None, ...]:
        return _v18_optical_status_words(self.status_word, self.status_word_1, self.status_word_2)

    @property
    def optical_saturated(self) -> bool | None:
        """Positive reference flags; incomplete/non-reporting-compatible status is unknown."""
        return _v18_optical_saturated(self.optical_status_words)

    @property
    def strap_fit_state_raw(self) -> int | None:
        """Bits 2-3 of inner[73] (diagnostic strap-fit indicator)."""
        if self.sleep_state_byte is None:
            return None
        return (self.sleep_state_byte >> 2) & 0x03

    @property
    def primary_flags_raw(self) -> int | None:
        """Bits 0-1 of inner[73], observed identical to v26 inner[73]."""
        if self.sleep_state_byte is None:
            return None
        return self.sleep_state_byte & 0x03

    @property
    def ir_source_selected(self) -> bool | None:
        if self.hr_quality_flags is None:
            return None
        return (self.hr_quality_flags & 0x10) != 0

    @property
    def hr_quality_counter(self) -> int | None:
        if self.hr_quality_flags is None:
            return None
        return self.hr_quality_flags & 0x0F

    @property
    def wearing(self) -> bool:
        if self.heart_rate <= 0:
            return False
        if (self.skin_temp_c is not None and math.isfinite(self.skin_temp_c)
                and -20 <= self.skin_temp_c < 25 and self.skin_temp_c != 0
                and self.dynamic_accel_g is not None and math.isfinite(self.dynamic_accel_g)
                and 0 <= self.dynamic_accel_g < 0.005):
            return False
        return True


def decode_spo2_candidate(raw: int | None) -> tuple[int | None, str | None]:
    """Classify the v18 SpO2 candidate byte (inner[74] / frame 82).

    The byte is tri-mode: 70-100 is the band's own candidate percentage, bit 7
    marks a saturation sentinel, any other nonzero value is a diagnostic code,
    and zero means absent. It is only populated while the band records sleep.

    This is a CANDIDATE, not a validated measurement. A public multi-night
    validation with real spread exists, but two other capture nights moved
    opposite to the vendor app, so the evidence is split. Never present the
    value as a clinical SpO2 or feed it into a score.
    """
    if raw is None or raw == 0:
        return None, "absent"
    if SPO2_CANDIDATE_MIN <= raw <= SPO2_CANDIDATE_MAX:
        return raw, "pct"
    if raw & SPO2_SATURATED_BIT:
        return None, "saturated"
    return None, "diagnostic"


def decode_v18(inner: bytes) -> V18Sample | None:
    """Decode a v18 per-second biometric summary.

    An implausible individual field is dropped, never the whole record: one
    artefact bpm must not discard that second's R-R beats, temperature and
    motion. Absence is reported as None/0 rather than fabricated.
    """
    if len(inner) < V18_MIN_READABLE or inner[1] != V18:
        return None
    header = parse_header(inner)
    if header is None:
        return None

    hr_raw = inner[14]
    hr = hr_raw if MIN_HR <= hr_raw <= MAX_HR else 0

    rr: list[int] = []
    rr_padding_valid = True
    declared = inner[15]
    # Unused slots may contain firmware-specific data. Frame integrity is
    # checked by the framing layer; decode only declared, plausible RR beats.
    if declared <= MAX_RR_COUNT:
        # Check padding bytes (offsets 16 + 2*declared ..< 24) for non-zero values.
        # Non-zero padding doesn't invalidate declared beats but flags lower confidence.
        for offset in range(16 + 2 * declared, 24):
            if inner[offset] != 0:
                rr_padding_valid = False
                break
        for i in range(declared):
            value = _i16(inner, 16 + 2 * i)
            if value is not None and MIN_RR_MS <= value <= MAX_RR_MS:
                rr.append(value)
    else:
        # Corrupted/oversized declared beat count (> 4) fails padding validity
        # matching Swift V18Decoder and Ghidra 0x1008d0a4c (RRIntervalsCountTooLarge).
        rr_padding_valid = False

    dyn = _f32(inner, 33)
    if dyn is not None and not (0 <= dyn <= FULL_SCALE_G):
        dyn = None

    quality = _f32(inner, 105)
    sleep_byte = inner[73] if len(inner) > 73 else None
    spo2_raw = inner[74] if len(inner) > 74 else None
    spo2_pct, spo2_status = decode_spo2_candidate(spo2_raw)

    axes = (_f32(inner, 37), _f32(inner, 41), _f32(inner, 45))
    gravity = None
    if all(a is not None and abs(a) <= FULL_SCALE_G for a in axes):
        gravity = (round(axes[0], 4), round(axes[1], 4), round(axes[2], 4))

    def temp(offset: int, scale: float) -> float | None:
        raw = _i16(inner, offset)
        if raw is None or raw in (-32768, 32767, 0):
            return None
        value = raw / scale
        return round(value, 2) if -20 <= value <= 80 else None

    def signed_byte(offset: int) -> int | None:
        if offset >= len(inner):
            return None
        val = inner[offset]
        return val - 256 if val >= 128 else val

    # Byte 35 is byte 2 of the f32 dynamic_accel_g at inner[33:37]
    # (134,016/775,385 false positives on real captures); never emit as respiration.
    native_resp = None

    return V18Sample(
        header=header,
        heart_rate=hr,
        rr_intervals_ms=rr,
        rr_padding_valid=rr_padding_valid,
        dynamic_accel_g=round(dyn, 4) if dyn is not None else None,
        gravity_g=gravity,
        step_motion_counter=_u16(inner, 49),
        step_cadence=inner[51] if len(inner) > 51 else None,
        activity_class=inner[55] if len(inner) > 55 else None,
        temp_aux1_c=temp(61, 10.0),
        temp_aux2_c=temp(63, 10.0),
        skin_temp_c=temp(65, 100.0),
        sleep_state_byte=sleep_byte,
        sleep_state=(sleep_byte >> 4) & 0x03 if sleep_byte is not None else None,
        cardiac_flags=inner[25] if len(inner) > 25 else None,
        hr_quality_flags=inner[28] if len(inner) > 28 else None,
        spo2_candidate_raw=spo2_raw,
        spo2_candidate_pct=spo2_pct,
        spo2_candidate_status=spo2_status,
        signal_quality_log_variance=round(quality, 4) if quality is not None else None,
        psnr_b=signed_byte(100),
        psnr_a=signed_byte(101),
        native_resp_rate_rpm=native_resp,
        heart_rate_alt=inner[29] if len(inner) > 29 else None,
        status_word=_u16(inner, 67),
        status_word_1=_u16(inner, 69),
        status_word_2=_u16(inner, 71),
        auxiliary_diagnostic_bytes=tuple(inner[i] for i in
            (24, 26, 27, 30, 31, 32, 53, 54, 56, 97, 98, 99))
            if len(inner) == 112 else None,
    )


def decode_record(inner: bytes) -> V18Sample | None:
    """Decode the per-second sample stream. Only v18 qualifies.

    v26 is deliberately not returned here: it is a 25-sample optical waveform,
    not a one-second summary, and mixing it into a 1 Hz series would corrupt
    every downstream metric. Use decode_v26 for it.
    """
    if len(inner) < 2 or inner[0] != 0x2F:
        return None
    if inner[1] == V18:
        return decode_v18(inner)
    return None


@dataclass
class V26Waveform:
    header: RecordHeader
    samples: list[int]
    saturated: bool
    dynamic_accel_g: float | None
    channel_state: int
    morphology_pass: int
    burst_seq: int = 0
    primary_flags_byte: int = 0
    aligned_tail_byte: int = 0
    raw_deltas: tuple[int, ...] | None = None
    anchor_bits_raw: int | None = None

    @property
    def first_ambiguous_index(self) -> int | None:
        if self.raw_deltas is None:
            return len(self.samples) if self.saturated else None
        return next((i for i, delta in enumerate(self.raw_deltas, 1)
                     if delta in (-32768, 32767)), None)

    @property
    def approximate_codes(self) -> tuple[int, ...]:
        if self.raw_deltas is None or not self.samples:
            return tuple(self.samples)
        codes = [self.samples[0]]
        for delta in self.raw_deltas:
            codes.append(codes[-1] + delta)
        return tuple(codes)

    @property
    def out_of_range_count(self) -> int:
        return sum(not -524288 <= code <= 524287 for code in self.approximate_codes)

    @property
    def rail_code_count(self) -> int:
        return sum(code in (-524288, 524287) for code in self.approximate_codes)

    @property
    def has_complete_non_rail_codes(self) -> bool:
        return (not self.saturated and len(self.approximate_codes) == 25
                and self.first_ambiguous_index is None
                and self.out_of_range_count == 0 and self.rail_code_count == 0)

    @property
    def is_clean_25hz_waveform(self) -> bool:
        return (self.header.ppg_sample_rate_hz == 25 and self.morphology_pass == 1
                and self.has_complete_non_rail_codes and len(set(self.approximate_codes)) > 1)

    @property
    def writer_state_field_compatible(self) -> bool:
        return 0 <= self.primary_flags_byte <= 3

    @property
    def unix(self) -> int:
        return self.header.unix

    @property
    def sample_rate_hz(self) -> int:
        return self.header.ppg_sample_rate_hz

    @property
    def duration_s(self) -> float:
        return len(self.samples) / self.sample_rate_hz


def decode_v26(inner: bytes) -> V26Waveform | None:
    """Reconstruct the absolute optical waveform from a delta-coded v26 record.

    The record carries one 20-bit absolute anchor followed by 24 int16 deltas,
    giving 25 samples. At the 25 Hz the header flag selects, that is exactly one
    second per record. The cumulative sum is load-bearing: on a real capture the
    raw delta block is 3.6x rougher than the reconstructed signal, and only the
    reconstruction reproduces the 49 beats v18 reported for the same window.

    The producer clamps adjacent differences to signed int16. A delta on
    either rail may hide clipping, so later samples are ambiguous. Keep the
    existing truncated samples view and retain all raw deltas separately;
    approximate_codes is diagnostic only, not a qualified waveform.
    """
    if len(inner) != V26_INNER_LEN or inner[1] != V26:
        return None
    header = parse_header(inner)
    if header is None:
        return None

    raw_anchor = struct.unpack_from("<I", inner, V26_ANCHOR_OFFSET)[0]
    upper12 = raw_anchor >> ANCHOR_BITS
    low20 = raw_anchor & ((1 << ANCHOR_BITS) - 1)
    if upper12 == 0x000:
        anchor = low20 - (1 << ANCHOR_BITS) if low20 >= (1 << (ANCHOR_BITS - 1)) else low20
    elif upper12 == 0xFFF and low20 >= (1 << (ANCHOR_BITS - 1)):
        anchor = low20 - (1 << ANCHOR_BITS)
    else:
        return None

    raw_deltas = struct.unpack_from(f"<{V26_DELTA_COUNT}h", inner, V26_DELTA_OFFSET)
    samples = [anchor]
    saturated = False
    for delta in raw_deltas:
        if delta in DELTA_RAILS:
            saturated = True
            break
        samples.append(samples[-1] + delta)

    accel = _f32(inner, V26_ACCEL_OFFSET)
    if accel is not None and not (0 <= accel <= FULL_SCALE_G):
        accel = None

    return V26Waveform(
        header=header,
        samples=samples,
        saturated=saturated,
        dynamic_accel_g=accel,
        channel_state=struct.unpack_from("<H", inner, V26_CHANNEL_STATE_OFFSET)[0],
        morphology_pass=inner[V26_MORPHOLOGY_OFFSET],
        burst_seq=struct.unpack_from("<H", inner, 13)[0],
        primary_flags_byte=inner[73],
        aligned_tail_byte=inner[75],
        raw_deltas=raw_deltas,
        anchor_bits_raw=raw_anchor,
    )


@dataclass(frozen=True)
class V21RawMetadata:
    """Exact wire metadata; range codes are NOT IMU register selectors.

    Preserve both complete prefixes, including declared counts, flags and
    signed bias words. ODR/FSR/bias interpretation is independent of the
    legacy scaled sample view. Never apply a second correction from a
    raw code without firmware-specific physical validation.
    """
    accel_prefix: bytes
    gyro_prefix: bytes

    def __post_init__(self):
        if len(self.accel_prefix) != 7 or len(self.gyro_prefix) != 12:
            raise ValueError("V21 metadata requires complete 7/12-byte prefixes")

    @property
    def imu_peripheral_raw(self) -> int:
        return self.accel_prefix[0]

    @property
    def accel_odr_raw(self) -> int:
        return struct.unpack_from("<H", self.accel_prefix, 1)[0]

    @property
    def accel_count_raw(self) -> int:
        return struct.unpack_from("<H", self.accel_prefix, 3)[0]

    @property
    def accel_range_raw(self) -> int:
        return self.accel_prefix[5]

    @property
    def accel_flags_raw(self) -> int:
        return self.accel_prefix[6]

    @property
    def gyro_odr_raw(self) -> int:
        return struct.unpack_from("<H", self.gyro_prefix, 0)[0]

    @property
    def gyro_count_raw(self) -> int:
        return struct.unpack_from("<H", self.gyro_prefix, 2)[0]

    @property
    def gyro_range_raw(self) -> int:
        return self.gyro_prefix[4]

    @property
    def gyro_flags_raw(self) -> int:
        return self.gyro_prefix[5]

    @property
    def gyro_bias_raw(self) -> tuple[int, int, int]:
        """Legacy name; the examined writer emits six zero bytes."""
        return struct.unpack_from("<3h", self.gyro_prefix, 6)

    @property
    def writer_fixed_fields_match(self) -> bool:
        """Fixed R21 writer shape only, not physical calibration."""
        return (self.accel_prefix[0] == 4 and self.accel_prefix[1:3] == b"\x64\x00"
                and self.accel_prefix[5] == 3 and self.gyro_prefix[:2] == b"\x64\x00"
                and self.gyro_prefix[4] == 5 and self.gyro_prefix[6:] == bytes(6))


@dataclass
class IMUBuffer:
    header: RecordHeader
    accel_g: list[tuple[float, float, float]]
    gyro_dps: list[tuple[float, float, float]]
    raw_metadata: V21RawMetadata | None = None
    # Count declared raw vectors, not individual clipped components.
    # None denotes unavailable raw evidence, including absent acceleration.
    accel_rail_sample_count: int | None = None
    gyro_rail_sample_count: int | None = None

    @property
    def unix(self) -> int:
        return self.header.unix

    @property
    def sample_rate_hz(self) -> int:
        return V21_SAMPLE_RATE_HZ

    @property
    def accel_count(self) -> int:
        return len(self.accel_g)

    @property
    def gyro_count(self) -> int:
        return len(self.gyro_dps)

    @property
    def gyro_warmup_sentinel_count(self) -> int:
        """Legacy negative-rail component count, not the vector rail count."""
        return sum(component == -2000.0 for sample in self.gyro_dps for component in sample)

    @property
    def gyro_has_warmup_sentinel_candidate(self) -> bool:
        return self.gyro_warmup_sentinel_count > 0

    @property
    def duration_s(self) -> float:
        return max(self.accel_count, self.gyro_count) / V21_SAMPLE_RATE_HZ

    def timestamp_at(self, index: int) -> float:
        return self.header.timestamp + index / V21_SAMPLE_RATE_HZ


def diagnose_v21_rejection(inner: bytes) -> str | None:
    """Return exact rejection reason when a 0x2F v21 / 0x2B buffer fails decode_v21."""
    if not inner or inner[0] not in (0x2F, 0x2B):
        pkt = f"0x{inner[0]:02X}" if inner else "empty"
        return f"v21_wrong_packet_type_{pkt}"
    if len(inner) != V21_INNER_LEN:
        return f"v21_bad_length_{len(inner)}"
    if inner[1] != V21:
        return f"v21_wrong_revision_{inner[1]}"
    accel_count = struct.unpack_from("<H", inner, V21_ACCEL_COUNT_OFFSET)[0]
    gyro_count = struct.unpack_from("<H", inner, V21_GYRO_COUNT_OFFSET)[0]
    if accel_count > V21_MAX_SAMPLES:
        return f"v21_accel_count_gt_{V21_MAX_SAMPLES}_{accel_count}"
    if gyro_count > V21_MAX_SAMPLES:
        return f"v21_gyro_count_gt_{V21_MAX_SAMPLES}_{gyro_count}"
    if accel_count == 0 and gyro_count == 0:
        return "v21_both_counts_zero"
    return None


def decode_v21_with_reason(inner: bytes) -> tuple[IMUBuffer | None, str | None]:
    """Decode a v21 six-axis IMU buffer, returning ``(buffer, None)`` or ``(None, reason)``."""
    reason = diagnose_v21_rejection(inner)
    if reason is not None:
        return None, reason
    accel_count = struct.unpack_from("<H", inner, V21_ACCEL_COUNT_OFFSET)[0]
    gyro_count = struct.unpack_from("<H", inner, V21_GYRO_COUNT_OFFSET)[0]
    header = _header_fields(inner)

    def block(
        start: int, count: int, scale: float, digits: int
    ) -> list[tuple[float, float, float]]:
        return [
            tuple(
                round(
                    struct.unpack_from(
                        "<h", inner, start + axis * V21_AXIS_STRIDE_BYTES + 2 * i
                    )[0]
                    * scale,
                    digits,
                )
                for axis in range(3)
            )
            for i in range(count)
        ]

    def rail_count(start: int, count: int) -> int | None:
        if count == 0:
            return None
        return sum(any(
            struct.unpack_from("<h", inner, start + axis * V21_AXIS_STRIDE_BYTES + 2 * i)[0]
            in (-32768, 32767) for axis in range(3)
        ) for i in range(count))

    return (
        IMUBuffer(
            header=header,
            accel_g=block(V21_ACCEL_OFFSET, accel_count, V21_ACCEL_G_PER_LSB, 4),
            gyro_dps=block(V21_GYRO_OFFSET, gyro_count, V21_GYRO_DPS_PER_LSB, 2),
            raw_metadata=V21RawMetadata(bytes(inner[13:20]), bytes(inner[620:632])),
            accel_rail_sample_count=rail_count(V21_ACCEL_OFFSET, accel_count),
            gyro_rail_sample_count=rail_count(V21_GYRO_OFFSET, gyro_count),
        ),
        None,
    )


def decode_v21(inner: bytes) -> IMUBuffer | None:
    """Decode a v21 six-axis IMU buffer (100 Hz, up to 100 samples per axis).

    Require revision 21, the 1232-byte layout, and a verified route (0x2F
    history or 0x2B live). Each axis block declares 0..100 samples, with at
    least one populated. Physical 50.43.1.0 and 50.44.1.0 startup frames
    carry accel=100, gyro=0 before gyro samples arrive. Unknown selectors
    with matching lengths/counts remain opaque instead of becoming IMU.

    Layout, from byte-level cross-project verification: an accelerometer block
    whose sample count is the u16 at inner[16], then x/y/z int16 blocks of 200
    bytes each from inner[20]; a gyroscope block whose count is the u16 at
    inner[622], then x/y/z int16 blocks of 200 bytes each from inner[632].
    Prefixes retain the peripheral selector, raw rate/range/count/flag fields
    and three signed gyro-bias words. The first halfword of each sensor
    prefix is a rate field candidate, not the sample array capacity. Counts
    are independent: read only declared samples, not stale capacity. The
    existing physical scale and nominal sample timing remain unchanged.
    """
    buf, _ = decode_v21_with_reason(inner)
    return buf


@dataclass
class V20Detector:
    selector: int
    range: int
    offset: int
    samples: tuple[int | None, ...]

    @property
    def offset_nanoamps(self) -> int:
        return self.offset * 10

    @property
    def saturated_sample_count(self) -> int:
        return sum(sample in (-524288, 524287) for sample in self.samples)

    @property
    def is_flatline(self) -> bool:
        return (len(self.samples) > 1 and self.samples[0] is not None
                and all(sample == self.samples[0] for sample in self.samples))


@dataclass
class V20OpticalBlock:
    source_a: int
    drive_a: int
    source_b: int
    drive_b: int
    detector_a: V20Detector
    detector_b: V20Detector
    flags: int

    @property
    def is_dark_block(self) -> bool:
        return self.drive_a == 0 and self.drive_b == 0

    @property
    def has_active_illumination(self) -> bool:
        return self.drive_a > 0 or self.drive_b > 0

    @property
    def drive_a_microamps(self) -> int:
        return self.drive_a * 10

    @property
    def drive_b_microamps(self) -> int:
        return self.drive_b * 10


@dataclass
class V20OpticalBuffer:
    header: RecordHeader
    raw_body: bytes
    sample_rate_hz: int | None
    blocks: list[V20OpticalBlock]
    afe_peripheral: int
    collection_configuration: int
    padding: int

    @property
    def unix(self) -> int:
        return self.header.unix

    @property
    def writer_fallback_route_raw(self) -> bool:
        """Header bit 0 selects the alternate fourth-block source in the writer."""
        return bool(self.header.flags & 1)


def decode_v20(inner: bytes) -> V20OpticalBuffer | None:
    """Decode historical Type 47 revision 20 from a CRC-verified inner frame."""
    return _decode_v20_body(inner, 0x2F)


def decode_live_v20(inner: bytes) -> V20OpticalBuffer | None:
    """Reference-derived Type 43 optical route, separate from history."""
    return _decode_v20_body(inner, 0x2B)


def _decode_v20_body(inner: bytes, packet_type: int) -> V20OpticalBuffer | None:
    if len(inner) != V20_INNER_LEN or inner[0] != packet_type or inner[1] != V20:
        return None
    header = _header_fields(inner)

    def detector(metadata: int, data: int, count: int) -> V20Detector:
        selector, adc_range, offset = struct.unpack_from("<BIh", inner, metadata)
        raw_samples = struct.unpack_from(f"<{count}i", inner, data)
        samples = tuple(value if -524288 <= value <= 524287 else None
                        for value in raw_samples)
        return V20Detector(selector, adc_range, offset, samples)

    blocks = []
    for index in range(V20_NUM_BLOCKS):
        start = V20_BODY_START + index * V20_BLOCK_LEN
        count, source_a, drive_a, source_b, drive_b = struct.unpack_from("<BBHBH", inner, start + 1)
        if count > 50:
            return None
        blocks.append(V20OpticalBlock(
            source_a, drive_a, source_b, drive_b,
            detector(start + 8, start + 22, count),
            detector(start + 15, start + 222, count),
            inner[start],
        ))
    rate, = struct.unpack_from("<H", inner, 15)
    return V20OpticalBuffer(header, inner[13:], rate or None, blocks,
                            inner[13], inner[14], inner[2127])


def v20_group3_alignment_candidates(inner: bytes) -> dict[str, tuple[tuple[int, ...], tuple[int, ...]]] | None:
    """Diagnostic-only comparison of disputed Group 3 detector offsets.

    Real capture replay (31 complete V20 frames) confirms that the existing
    five-block parser starts Group 3 at 1305/1505. The 1304/1504
    interpretation is shifted one byte and yields values divisible by 256.
    Return both interpretations to preserve the forensic comparison.
    Optical channel identity and ADC calibration remain unverified.
    """
    if len(inner) != V20_INNER_LEN or inner[0] != 0x2F or inner[1] != V20:
        return None
    return {
        "existing_1305_1505": (
            struct.unpack_from("<25I", inner, 1305),
            struct.unpack_from("<25I", inner, 1505),
        ),
        "capture_candidate_1304_1504": (
            struct.unpack_from("<25I", inner, 1304),
            struct.unpack_from("<25I", inner, 1504),
        ),
    }


@dataclass
class V20DrainQuality:
    """Tracks aggregate sample quality metrics across decoded V20 optical frames."""
    frames: int = 0
    invalid_samples: int = 0
    saturated_samples: int = 0
    flatline_slots: int = 0
    dark_active_blocks: int = 0
    # Declared counts, not the fixed capacity of each detector. An empty
    # detector is not a zero-valued optical sample.
    declared_samples: int = 0
    valid_samples: int = 0
    empty_detector_slots: int = 0

    @property
    def valid_sample_fraction(self) -> float | None:
        """Container validity only; rail samples are valid codes, not usable physiology."""
        return self.valid_samples / self.declared_samples if self.declared_samples else None

    def record(self, frame: V20OpticalBuffer) -> None:
        self.frames += 1
        for block in frame.blocks:
            if block.is_dark_block and (block.detector_a.samples or block.detector_b.samples):
                self.dark_active_blocks += 1
            for slot in (block.detector_a, block.detector_b):
                count = len(slot.samples)
                invalid = sum(sample is None for sample in slot.samples)
                self.declared_samples += count
                self.valid_samples += count - invalid
                self.invalid_samples += invalid
                if count == 0:
                    self.empty_detector_slots += 1
                self.saturated_samples += slot.saturated_sample_count
                if slot.is_flatline:
                    self.flatline_slots += 1

    def diagnostic_summary(self) -> dict:
        """Aggregate counters only; no raw waveform or clinical quality claim."""
        return {
            "frames": self.frames,
            "declared_samples": self.declared_samples,
            "valid_samples": self.valid_samples,
            "invalid_samples": self.invalid_samples,
            "valid_sample_fraction": self.valid_sample_fraction,
            "saturated_samples": self.saturated_samples,
            "empty_detector_slots": self.empty_detector_slots,
            "flatline_slots": self.flatline_slots,
            "dark_active_blocks": self.dark_active_blocks,
        }


@dataclass
class V22QueuedOptical:
    """R22 version 9/subversion 0: numeric channel identity, modulo 2^32 deltas."""
    channel: int
    sample_bits: list[int]
    first_ambiguous_index: int | None
    packed_metadata: int

    @property
    def is_retained_channel(self) -> bool:
        return self.channel != 0

    # R22 v9/sub0 reference-defined raw bit groups, not physical units.
    @property
    def metadata_group_raw(self) -> int:
        return self.packed_metadata & 3

    @property
    def metadata_bit2_raw(self) -> int:
        return (self.packed_metadata >> 2) & 1

    @property
    def metadata_bit3_raw(self) -> int:
        return (self.packed_metadata >> 3) & 1

    @property
    def metadata_bits4_to5_raw(self) -> int:
        return (self.packed_metadata >> 4) & 3

    @property
    def metadata_bits6_to7_raw(self) -> int:
        return (self.packed_metadata >> 6) & 3

    @property
    def metadata_bits8_to11_raw(self) -> int:
        return (self.packed_metadata >> 8) & 15

    @property
    def metadata_upper_nibble_raw(self) -> int:
        return (self.packed_metadata >> 12) & 15


@dataclass
class V22OpticalWindow:
    inner_offset: int
    first_adc: int
    deltas: list[int]
    unassigned_trailing_word_raw: int | None = None

    @property
    def first_ambiguous_index(self) -> int | None:
        for i, delta in enumerate(self.deltas):
            if delta in DELTA_RAILS:
                return i + 1
        return None

    @property
    def approximate_codes(self) -> list[int]:
        code = self.first_adc
        out = [code]
        for delta in self.deltas:
            code += delta
            out.append(code)
        return out


@dataclass
class V22TaggedFields:
    windows: list[V22OpticalWindow]
    embedded_unix: int | None
    motion_delta_raw: float | None
    channel_state_raw: int | None
    primary_flags_raw: int | None
    acceleration_axes_g: list[list[float]]


@dataclass(frozen=True)
class V22QueuedWireFields:
    prefix_word_raw: int
    prefix_halfword_raw: int
    numeric_field_raw: int
    anchor_bits: int
    deltas_raw: tuple[int, ...]
    suffix_word_raw: int
    packed_metadata_raw: int
    flag_raw: int
    reserved_byte_raw: int
    channel_raw: int
    opaque_tail: bytes


@dataclass(frozen=True)
class V22Tag5WireFields:
    """Raw tag-5 reference writer view; no physical freshness or validity claim."""
    embedded_word_raw: int
    prefix_halfwords_raw: tuple[int, int]
    anchor_bits: int
    deltas_raw: tuple[int, ...]
    suffix_word_raw: int
    suffix_halfword_raw: int
    source_flag_raw: int
    source_processing_result_raw: int
    copied_ring_suffix_raw: bytes
    opaque_tail: bytes


@dataclass(frozen=True)
class V22Tag6WireFields:
    """Raw body fields corroborated by the pinned 50.41.1.0 tag-6 writer.

    No calibration, units, timing or freshness is inferred from metadata.
    The final two bytes were not written by this routine and remain opaque.
    """
    prefix_halfword_raw: int
    prefix_byte_raw: int
    acceleration_axes_raw: tuple[tuple[int, ...], ...]
    axis_activity_counters_raw: tuple[int, int, int]
    suffix_byte_raw: int
    suffix_halfword_raw: int
    opaque_tail: bytes

    @property
    def suffix_high_byte_zero(self) -> bool:
        """The observed writer zero-extends an input byte; diagnostic only."""
        return self.suffix_halfword_raw <= 0xFF

    @property
    def acceleration_g(self) -> tuple[tuple[float, ...], ...]:
        """Convert 25 Hz raw int16 axes to g using verified 1/4096 LSB/g scaling."""
        scale = 1.0 / 4096.0
        return tuple(tuple(v * scale for v in axis) for axis in self.acceleration_axes_raw)

    @property
    def mean_gravity_g(self) -> tuple[float, float, float] | None:
        axes = self.acceleration_g
        if len(axes) != 3 or any(not ax for ax in axes):
            return None
        return (
            sum(axes[0]) / len(axes[0]),
            sum(axes[1]) / len(axes[1]),
            sum(axes[2]) / len(axes[2]),
        )

    @property
    def axis_zero_crossings(self) -> tuple[int, int, int]:
        """X/Y/Z sign-change zero-crossings around window mean (0x000b1b04..0x000b1b50)."""
        return self.axis_activity_counters_raw

    @property
    def dynamic_accel_peak_jerk_g(self) -> float | None:
        """Max adjacent 25 Hz sample-to-sample magnitude delta |mag[i] - mag[i-1]| in g."""
        axes = self.acceleration_g
        if len(axes) != 3 or len(axes[0]) < 2 or not (len(axes[0]) == len(axes[1]) == len(axes[2])):
            return None
        mags = [
            math.sqrt(axes[0][i] ** 2 + axes[1][i] ** 2 + axes[2][i] ** 2)
            for i in range(len(axes[0]))
        ]
        return max(abs(mags[i] - mags[i - 1]) for i in range(1, len(mags)))


@dataclass(frozen=True)
class V22Tag3FirmwareLayout:
    """Candidate layout from the pinned firmware 50.41.1.0 tag-3 writer.

    The writer stores 23 deltas per anchor, not 24. Two intervening words
    are not written by that routine. This view is research-only: the outer
    packet linkage and cross-firmware equivalence are not yet established.
    """
    windows: tuple[V22OpticalWindow, V22OpticalWindow]
    unwritten_words_raw: tuple[int, int]
    signal_words_raw: tuple[int, ...]
    metadata_words_raw: tuple[int, int, int]
    flags_raw: tuple[int, int]
    opaque_tail: bytes


@dataclass
class V22Metadata:
    flags_snapshot_raw: int | None = None
    unnamed_floats: tuple[float | None, ...] = ()
    extended_metrics_raw: bytes = b""
    acceleration_tail_raw: bytes = b""
    embedded_pip_counter: int | None = None
    embedded_morphology_raw: int | None = None


@dataclass
class V22ResearchRecord:
    header: RecordHeader
    tag: int
    raw_body: bytes

    @property
    def unix(self) -> int:
        return self.header.unix

    @property
    def is_optical_ring_copy_of_r26(self) -> bool:
        """True for R22 Tag-5 copies of the 72B PIP ring buffer shared with R26."""
        return self.tag == 5 and len(self.raw_body) == 163 and self.raw_body[1] == 0

    @property
    def is_unsupported_opaque_tag8(self) -> bool:
        """Tag 8 has no wire body serializer in Maverick 50.41.1.0; keep opaque."""
        return self.tag == 8

    @property
    def tag3_firmware_layout(self) -> V22Tag3FirmwareLayout | None:
        """Separate writer-backed 24-sample windows from unwritten words.

        Do not silently substitute this for the reference-based tagged_fields
        view or use it for physiological scoring before capture validation.
        """
        body = self.raw_body
        if len(body) != 163 or self.tag != 3 or body[:2] != b"\x03\x00":
            return None
        windows = tuple(
            V22OpticalWindow(
                offset + V22_TAG_OFFSET,
                struct.unpack_from("<i", body, offset)[0],
                list(struct.unpack_from("<23h", body, offset + 4)),
            )
            for offset in (2, 54)
        )
        return V22Tag3FirmwareLayout(
            windows=(windows[0], windows[1]),
            unwritten_words_raw=(struct.unpack_from("<H", body, 52)[0],
                                 struct.unpack_from("<H", body, 104)[0]),
            signal_words_raw=struct.unpack_from("<5I", body, 106),
            metadata_words_raw=struct.unpack_from("<3H", body, 126),
            flags_raw=(body[132], body[133]),
            opaque_tail=body[134:163],
        )

    @property
    def tag5_wire_fields(self) -> V22Tag5WireFields | None:
        """Compare tag 5/sub0 with the pinned 50.41.1.0 ring copy.

        Neither copied byte 69 nor the unwritten tail is a validity gate.
        This additive raw view does not establish installed firmware identity.
        """
        body = self.raw_body
        if len(body) != 163 or self.tag != 5 or body[:2] != b"\x05\x00":
            return None
        return V22Tag5WireFields(
            embedded_word_raw=struct.unpack_from("<I", body, 2)[0],
            prefix_halfwords_raw=struct.unpack_from("<2H", body, 6),
            anchor_bits=struct.unpack_from("<I", body, 10)[0],
            deltas_raw=struct.unpack_from("<24h", body, 14),
            suffix_word_raw=struct.unpack_from("<I", body, 62)[0],
            suffix_halfword_raw=struct.unpack_from("<H", body, 66)[0],
            source_flag_raw=body[68],
            source_processing_result_raw=body[69],
            copied_ring_suffix_raw=body[2:70],
            opaque_tail=body[70:163],
        )

    @property
    def tag6_wire_fields(self) -> V22Tag6WireFields | None:
        """Expose exact raw tag-6 offsets without changing the existing decoder."""
        body = self.raw_body
        if len(body) != 163 or self.tag != 6 or body[:2] != b"\x06\x00":
            return None
        return V22Tag6WireFields(
            prefix_halfword_raw=struct.unpack_from("<H", body, 2)[0],
            prefix_byte_raw=body[4],
            acceleration_axes_raw=tuple(struct.unpack_from("<25h", body, start)
                                        for start in (5, 55, 105)),
            axis_activity_counters_raw=(body[155], body[156], body[157]),
            suffix_byte_raw=body[158],
            suffix_halfword_raw=struct.unpack_from("<H", body, 159)[0],
            opaque_tail=body[161:163],
        )

    @property
    def queued_wire_fields(self) -> V22QueuedWireFields | None:
        body = self.raw_body
        if len(body) != 163 or body[:2] != b"\x09\x00" or body[120] > 5:
            return None
        return V22QueuedWireFields(
            struct.unpack_from("<I", body, 2)[0],
            struct.unpack_from("<H", body, 6)[0],
            struct.unpack_from("<H", body, 8)[0],
            struct.unpack_from("<I", body, 10)[0],
            struct.unpack_from("<49h", body, 14),
            struct.unpack_from("<I", body, 112)[0],
            struct.unpack_from("<H", body, 116)[0],
            body[118], body[119], body[120], body[121:163],
        )

    @property
    def queued_optical(self) -> V22QueuedOptical | None:
        """Decode R22 v9/sub0 queued optical stream when present."""
        if len(self.raw_body) != 163 or self.raw_body[0] != 9 or self.raw_body[1] != 0:
            return None
        if self.raw_body[120] > 5:
            return None
        value = struct.unpack_from("<I", self.raw_body, 10)[0]
        samples = [value]
        ambiguous: int | None = None
        for i in range(49):
            d = struct.unpack_from("<h", self.raw_body, 14 + i * 2)[0]
            if ambiguous is None and d in DELTA_RAILS:
                ambiguous = i + 1
            value = (value + d) & 0xFFFFFFFF
            samples.append(value)
        return V22QueuedOptical(
            channel=self.raw_body[120],
            sample_bits=samples,
            first_ambiguous_index=ambiguous,
            packed_metadata=struct.unpack_from("<H", self.raw_body, 116)[0],
        )

    @property
    def legacy_tag3_windows(self) -> list[V22OpticalWindow] | None:
        """Alternate raw 24-delta interpretation, not the primary writer view."""
        if self.tag != 3 or len(self.raw_body) != 163 or self.raw_body[1] != 0:
            return None
        return [
            V22OpticalWindow(offset, struct.unpack_from("<i", self.raw_body, offset - V22_TAG_OFFSET)[0],
                             list(struct.unpack_from("<24h", self.raw_body, offset + 4 - V22_TAG_OFFSET)))
            for offset in (15, 67)
        ]

    # #525: Tag-specific raw metadata, never decode the stale carrier tail.
    @property
    def metadata(self) -> V22Metadata | None:
        """Tag-specific raw metadata, never decode the stale carrier tail."""
        body = self.raw_body
        if (len(body) != 163 or body[0] != self.tag or body[1] != 0
                or self.tag not in V22_KNOWN_TAGS):
            return None

        def at(inner: int) -> int:
            return inner - V22_TAG_OFFSET

        def f32(inner: int) -> float | None:
            value = struct.unpack_from("<f", body, at(inner))[0]
            return value if math.isfinite(value) else None

        if self.tag in (1, 2, 3, 4):
            base = 119 if self.tag == 3 else 117
            return V22Metadata(
                flags_snapshot_raw=body[at(base + 1)],
                unnamed_floats=tuple(f32(base + i) for i in (8, 12, 16)),
                extended_metrics_raw=body[at(144):at(155)] if self.tag in (2, 4) else b"",
            )
        if self.tag == 5:
            return V22Metadata(
                embedded_pip_counter=struct.unpack_from("<H", body, at(21))[0],
                embedded_morphology_raw=body[at(82)],
            )
        if self.tag == 6:
            return V22Metadata(acceleration_tail_raw=body[at(168):at(176)])
        return None

    @property
    def tagged_fields(self) -> V22TaggedFields | None:
        """Decode OpenStrap capture-backed R22 tags 1..6 (requires subversion == 0)."""
        if len(self.raw_body) != 163 or self.raw_body[1] != 0 or self.tag not in V22_KNOWN_TAGS:
            return None

        def byte(inner_off: int) -> int:
            return self.raw_body[inner_off - V22_TAG_OFFSET]

        def u16(inner_off: int) -> int:
            return struct.unpack_from("<H", self.raw_body, inner_off - V22_TAG_OFFSET)[0]

        def i16(inner_off: int) -> int:
            return struct.unpack_from("<h", self.raw_body, inner_off - V22_TAG_OFFSET)[0]

        def u32(inner_off: int) -> int:
            return struct.unpack_from("<I", self.raw_body, inner_off - V22_TAG_OFFSET)[0]

        def i32(inner_off: int) -> int:
            return struct.unpack_from("<i", self.raw_body, inner_off - V22_TAG_OFFSET)[0]

        def f32(inner_off: int) -> float | None:
            val = struct.unpack_from("<f", self.raw_body, inner_off - V22_TAG_OFFSET)[0]
            return val if math.isfinite(val) else None

        def window(offset: int, count: int, unassigned_word: int | None = None) -> V22OpticalWindow:
            deltas = [i16(offset + 4 + 2 * i) for i in range(count)]
            return V22OpticalWindow(offset, i32(offset), deltas, unassigned_word)

        if self.tag in (1, 2, 4):
            return V22TaggedFields(
                windows=[window(15, 49)],
                embedded_unix=None,
                motion_delta_raw=f32(121),
                channel_state_raw=u16(137),
                primary_flags_raw=byte(143),
                acceleration_axes_g=[],
            )
        if self.tag == 3:
            return V22TaggedFields(
                # 0x6893e/0x6896e: 23 written deltas. 0x4f7e0 copies
                # the tagged body to the R22 envelope. Keep extra words raw.
                windows=[window(15, 23, u16(65)), window(67, 23, u16(117))],
                embedded_unix=None,
                motion_delta_raw=f32(123),
                channel_state_raw=u16(139),
                primary_flags_raw=byte(145),
                acceleration_axes_g=[],
            )
        if self.tag == 5:
            return V22TaggedFields(
                windows=[window(23, 24)],
                embedded_unix=u32(15),
                motion_delta_raw=f32(75),
                channel_state_raw=u16(79),
                primary_flags_raw=byte(81),
                acceleration_axes_g=[],
            )
        if self.tag == 6:
            axes = [
                [i16(start + 2 * i) / 4096.0 for i in range(25)]
                for start in (18, 68, 118)
            ]
            return V22TaggedFields(
                windows=[],
                embedded_unix=None,
                motion_delta_raw=None,
                channel_state_raw=None,
                primary_flags_raw=None,
                acceleration_axes_g=axes,
            )
        return None

    @property
    def has_known_layout(self) -> bool:
        # A familiar tag does not establish an unknown subversion's layout.
        # Match the actual supported decoders while retaining every raw body.
        return self.tagged_fields is not None or self.queued_optical is not None


def decode_v22(inner: bytes) -> V22ResearchRecord | None:
    """Decode a v22 research / diagnostic telemetry record (176 bytes inner).

    inner[13] selects one of six tagged layouts. Diagnostic telemetry,
    NOT a 1 Hz biometric summary.
    """
    if len(inner) != V22_INNER_LEN or inner[0] != 0x2F or inner[1] != V22:
        return None
    header = parse_header(inner)
    if header is None:
        return None
    tag = inner[V22_TAG_OFFSET]
    return V22ResearchRecord(header=header, tag=tag, raw_body=inner[V22_TAG_OFFSET:])


R16 = 16
R16_MIN_INNER_LEN = 1571
R16_MAX_SAMPLES = 500
R16_MAX_LEADS = 11
R17 = 17
R17_FIXED_LEN = 26
R17_MAX_SAMPLES = 100


@dataclass(frozen=True)
class ECGStatus:
    """Uncalibrated ECG status block at inner[13:24] (R16 and R17)."""
    quality_code: int
    state_bits: int
    classifier_code: int
    classifier_state: int
    progress_raw: int
    flags_raw: int
    hr_related_raw: int
    additional_hr_raw: int
    hrv_related_raw: int
    reserved: int

    @property
    def variability_raw(self) -> int | None:
        return None if self.hrv_related_raw == 0xFFFF else self.hrv_related_raw

    @property
    def entered_state_one_bit_raw(self) -> bool:
        return bool(self.state_bits & 0x01)

    @property
    def state_one_bit_raw(self) -> bool:
        return bool(self.state_bits & 0x02)

    @property
    def one_to_two_transition_bit_raw(self) -> bool:
        return bool(self.state_bits & 0x04)

    @property
    def presence_bit_raw(self) -> bool:
        return bool(self.state_bits & 0x08)

    @property
    def state_reserved_bits_raw(self) -> int:
        return self.state_bits & 0xF0


def _parse_ecg_status(inner: bytes) -> ECGStatus:
    return ECGStatus(
        quality_code=inner[13],
        state_bits=inner[14],
        classifier_code=inner[15],
        classifier_state=inner[16],
        progress_raw=inner[17],
        flags_raw=inner[18],
        hr_related_raw=inner[19],
        additional_hr_raw=inner[20],
        hrv_related_raw=_u16(inner, 21) or 0,
        reserved=inner[23],
    )


@dataclass(frozen=True)
class R17Packet:
    packet_type: int
    header: RecordHeader
    status: ECGStatus
    samples: tuple[int, ...]
    tail: bytes

    @property
    def unix(self) -> int:
        return self.header.unix

    @property
    def is_live(self) -> bool:
        return self.packet_type == 0x2B


def decode_r17(inner: bytes, *, allow_stored: bool = True) -> R17Packet | None:
    """Decode filtered ECG revision 17 from live Type 43 (0x2B) or historical Type 47 (0x2F)."""
    if len(inner) < R17_FIXED_LEN or inner[1] != R17:
        return None
    pt = inner[0]
    if pt != 0x2B and not (allow_stored and pt == 0x2F):
        return None
    count = _u16(inner, 24)
    if count is None or count > R17_MAX_SAMPLES:
        return None
    end = R17_FIXED_LEN + 2 * count
    if len(inner) < end:
        return None
    header = _header_fields(inner)
    samples = struct.unpack_from(f"<{count}h", inner, R17_FIXED_LEN) if count else ()
    return R17Packet(
        packet_type=pt,
        header=header,
        status=_parse_ecg_status(inner),
        samples=samples,
        tail=bytes(inner[end:]),
    )


@dataclass(frozen=True)
class R16Sample:
    code: int
    flags_and_reserved: int

    @property
    def sample_flag6_raw(self) -> bool:
        return bool(self.flags_and_reserved & 0x40)

    @property
    def lead_state_flag7_raw(self) -> bool:
        return bool(self.flags_and_reserved & 0x80)

    @property
    def reserved_bits_raw(self) -> int:
        return self.flags_and_reserved & 0x3C


@dataclass(frozen=True)
class R16Packet:
    packet_type: int
    header: RecordHeader
    status: ECGStatus
    samples: tuple[R16Sample, ...]
    lead_i: tuple[int, ...]
    lead_q: tuple[int, ...]
    tail: bytes

    @property
    def unassigned_status_byte20_raw(self) -> int:
        """R16 writer skips this slot; retain its exact raw byte."""
        return self.status.additional_hr_raw

    @property
    def unix(self) -> int:
        return self.header.unix

    @property
    def is_live(self) -> bool:
        return self.packet_type == 0x2B


def decode_r16(inner: bytes, *, allow_stored: bool = True) -> R16Packet | None:
    """Decode raw 18-bit ECG + lead IQ revision 16 from live (0x2B) or stored (0x2F)."""
    if len(inner) < R16_MIN_INNER_LEN or inner[1] != R16:
        return None
    pt = inner[0]
    if pt != 0x2B and not (allow_stored and pt == 0x2F):
        return None
    count = _u16(inner, 24)
    lead_count = inner[1526]
    if count is None or count > R16_MAX_SAMPLES or lead_count > R16_MAX_LEADS:
        return None
    samples = []
    for index in range(count):
        i = 26 + 3 * index
        raw = ((inner[i] & 0x03) << 16) | (inner[i + 1] << 8) | inner[i + 2]
        signed = raw - 262_144 if raw >= 131_072 else raw
        samples.append(R16Sample(code=signed, flags_and_reserved=inner[i] & 0xFC))
    lead_i = struct.unpack_from(f"<{lead_count}h", inner, 1527) if lead_count else ()
    lead_q = struct.unpack_from(f"<{lead_count}h", inner, 1549) if lead_count else ()
    return R16Packet(
        packet_type=pt,
        header=_header_fields(inner),
        status=_parse_ecg_status(inner),
        samples=tuple(samples),
        lead_i=lead_i,
        lead_q=lead_q,
        tail=bytes(inner[R16_MIN_INNER_LEN:]),
    )


def decode_historical_telemetry(
    inner: bytes,
) -> tuple[str, V18Sample | V20OpticalBuffer | IMUBuffer | V22ResearchRecord | V26Waveform | R16Packet | R17Packet] | None:
    """Dispatch any supported Type 47 (or Type 43 live raw/ECG) inner payload to its decoder."""
    if len(inner) < 2:
        return None
    pt, ver = inner[0], inner[1]
    if pt == 0x2F:
        if ver == V18:
            rec = decode_v18(inner)
            return ("v18", rec) if rec is not None else None
        if ver == V26:
            rec = decode_v26(inner)
            return ("v26", rec) if rec is not None else None
        if ver == V20:
            rec = decode_v20(inner)
            return ("v20", rec) if rec is not None else None
        if ver == V21 and len(inner) == V21_INNER_LEN:
            rec = decode_v21(inner)
            return ("v21", rec) if rec is not None else None
        if ver == V22:
            rec = decode_v22(inner)
            return ("v22", rec) if rec is not None else None
        if ver == R17:
            rec = decode_r17(inner, allow_stored=True)
            return ("r17", rec) if rec is not None else None
        if ver == R16:
            rec = decode_r16(inner, allow_stored=True)
            return ("r16", rec) if rec is not None else None
    elif pt == 0x2B:
        if len(inner) == V21_INNER_LEN:
            rec = decode_v21(inner)
            return ("v21", rec) if rec is not None else None
        if ver == R17:
            rec = decode_r17(inner, allow_stored=False)
            return ("r17", rec) if rec is not None else None
        if ver == R16:
            rec = decode_r16(inner, allow_stored=False)
            return ("r16", rec) if rec is not None else None
    return None
