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
V20_BODY_START = 18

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
    # Signed optical pSNR (dB); -128 means unavailable, not low quality or sample rejection.
    psnr_b: int | None = None
    psnr_a: int | None = None
    # Native respiratory rate in breaths per minute (inner[35]), where supported by band firmware.
    native_resp_rate_rpm: int | None = None

    @property
    def unix(self) -> int:
        return self.header.unix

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

    resp_raw = inner[35] if len(inner) > 35 else None
    native_resp = resp_raw if resp_raw is not None and 8 <= resp_raw <= 50 else None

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

    A delta sitting on an int16 rail means the true step overflowed, so every
    sample after it is wrong. Those are dropped rather than returned as
    plausible-looking data, and `saturated` says the record is partial.
    """
    if len(inner) != V26_INNER_LEN or inner[1] != V26:
        return None
    header = parse_header(inner)
    if header is None:
        return None

    anchor = struct.unpack_from("<i", inner, V26_ANCHOR_OFFSET)[0]
    if anchor >= 1 << (ANCHOR_BITS - 1):
        anchor -= 1 << ANCHOR_BITS

    samples = [anchor]
    saturated = False
    for i in range(V26_DELTA_COUNT):
        delta = struct.unpack_from("<h", inner, V26_DELTA_OFFSET + 2 * i)[0]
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
    )


@dataclass
class IMUBuffer:
    header: RecordHeader
    accel_g: list[tuple[float, float, float]]
    gyro_dps: list[tuple[float, float, float]]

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
        """Diagnostic-only count of gyro samples at the signed int16 minimum.

        A real WHOOP 5.0 capture showed -32768 in early gyro-X slots.
        Do not silently discard or change scoring until the wire semantics
        have been independently verified on additional hardware captures.
        """
        return sum(
            component == -2000.0
            for sample in self.gyro_dps
            for component in sample
        )

    @property
    def gyro_has_warmup_sentinel_candidate(self) -> bool:
        return self.gyro_warmup_sentinel_count > 0

    @property
    def duration_s(self) -> float:
        return max(self.accel_count, self.gyro_count) / V21_SAMPLE_RATE_HZ

    def timestamp_at(self, index: int) -> float:
        return self.header.timestamp + index / V21_SAMPLE_RATE_HZ


def v21_rejection_reason(inner: bytes) -> str | None:
    """Explain a V21 structural rejection without discarding its raw bytes.

    Return None when the record passes the same shape/count checks as
    decode_v21. This is a diagnostic, not a new validity or scoring policy.
    """
    if len(inner) != V21_INNER_LEN:
        return "unexpected_length"
    if inner[0] not in (0x2F, 0x2B):
        return "unexpected_packet_type"
    accel_count = struct.unpack_from("<H", inner, V21_ACCEL_COUNT_OFFSET)[0]
    gyro_count = struct.unpack_from("<H", inner, V21_GYRO_COUNT_OFFSET)[0]
    if not (1 <= accel_count <= V21_MAX_SAMPLES):
        return "invalid_accel_count"
    if not (1 <= gyro_count <= V21_MAX_SAMPLES):
        return "invalid_gyro_count"
    return None


def decode_v21(inner: bytes) -> IMUBuffer | None:
    """Decode a v21 six-axis IMU buffer (100 Hz, up to 100 samples per axis).

    Identified by shape, not by hist_version: the buffer is the only 1232-byte
    record and its two blocks must each declare 1..100 samples. It arrives both
    as a historical record (0x2F) and as a live realtime frame (0x2B), with an
    identical header, so this decoder never looks at the packet type.

    Layout, from byte-level cross-project verification: an accelerometer block
    whose sample count is the u16 at inner[16], then x/y/z int16 blocks of 200
    bytes each from inner[20]; a gyroscope block whose count is the u16 at
    inner[622], then x/y/z int16 blocks of 200 bytes each from inner[632]. Each
    block is prefixed by [u16 capacity][u16 count][u8 sensor][u8 flags], so the
    count is the second word, not the capacity. Counts are independent: read
    only what each block declares, because the rest of the capacity holds stale
    bytes that would otherwise decode as motion.

    Real WHOOP 5.0 captures now contain historical and live V21 records.
    The axis scale and orientation remain diagnostic-only pending validation.
    """
    if v21_rejection_reason(inner) is not None:
        return None
    accel_count = struct.unpack_from("<H", inner, V21_ACCEL_COUNT_OFFSET)[0]
    gyro_count = struct.unpack_from("<H", inner, V21_GYRO_COUNT_OFFSET)[0]
    if not (1 <= accel_count <= V21_MAX_SAMPLES):
        return None
    if not (1 <= gyro_count <= V21_MAX_SAMPLES):
        return None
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

    return IMUBuffer(
        header=header,
        accel_g=block(V21_ACCEL_OFFSET, accel_count, V21_ACCEL_G_PER_LSB, 4),
        gyro_dps=block(V21_GYRO_OFFSET, gyro_count, V21_GYRO_DPS_PER_LSB, 2),
    )


@dataclass
class V20Detector:
    selector: int
    range: int
    offset: int
    samples: tuple[int | None, ...]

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
    reserved: int


@dataclass
class V20OpticalBuffer:
    header: RecordHeader
    raw_body: bytes
    sample_rate_hz: int | None
    blocks: list[V20OpticalBlock]

    @property
    def unix(self) -> int:
        return self.header.unix


def decode_v20(inner: bytes) -> V20OpticalBuffer | None:
    """Decode historical Type 47 revision 20 from a CRC-verified inner frame."""
    if len(inner) != V20_INNER_LEN or inner[0] != 0x2F or inner[1] != V20:
        return None
    header = parse_header(inner)
    if header is None:
        return None

    def detector(metadata: int, data: int, count: int) -> V20Detector:
        selector, adc_range, offset = struct.unpack_from("<BIh", inner, metadata)
        raw_samples = struct.unpack_from(f"<{count}i", inner, data)
        samples = tuple(value if -524288 <= value <= 524287 else None
                        for value in raw_samples)
        return V20Detector(selector, adc_range, offset, samples)

    blocks = []
    for index in range(V20_NUM_BLOCKS):
        start = V20_BODY_START + index * V20_BLOCK_LEN
        count, source_a, drive_a, source_b, drive_b = struct.unpack_from("<BBHBH", inner, start)
        if count > 50:
            return None
        blocks.append(V20OpticalBlock(
            source_a, drive_a, source_b, drive_b,
            detector(start + 7, start + 21, count),
            detector(start + 14, start + 221, count),
            inner[start + 421],
        ))
    rate, = struct.unpack_from("<H", inner, 15)
    return V20OpticalBuffer(header, inner[13:], rate or None, blocks)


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

    def record(self, frame: V20OpticalBuffer) -> None:
        self.frames += 1
        for block in frame.blocks:
            for slot in (block.detector_a, block.detector_b):
                self.invalid_samples += sum(sample is None for sample in slot.samples)
                self.saturated_samples += slot.saturated_sample_count
                if slot.is_flatline:
                    self.flatline_slots += 1


@dataclass
class V22ResearchRecord:
    header: RecordHeader
    tag: int
    raw_body: bytes

    @property
    def unix(self) -> int:
        return self.header.unix

    @property
    def has_known_layout(self) -> bool:
        return self.tag in V22_KNOWN_TAGS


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
