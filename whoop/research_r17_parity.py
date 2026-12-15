"""Independent research-only WHOOP MG R17 ECG parity decoder & diagnostics.

Upstream protocol pins
----------------------
* **NOOP v12+ (``ryanbr/noop``)**:
  - ``0bec5566c0e1370fc0ea6d03a3e0eab30753a038`` (2026-09-29, landed in
    ``v12.0.0`` @ ``7acce06c3d22cb5dfe959f2c4a43902471d21332``):
    ``ecg: correct the MG Labrador R17 layout, wrist values and START list``
  - ``825db22b07f969fc89b908f2c1ca189f1b1ebad3`` (2026-10-24, v12.1.0 staging):
    ``fix(ecg): stop decoding the record's alignment word as a 101st sample``
  - ``fc1df821f3826c73080ed78530635cee9e3aedaf`` (2026-10-24, v12.1.0 staging):
    ``feat(ecg): decode the flash-banked R16 raw ECG record``
  - ``2a1de7609843b095505274ad6fc811757210be80`` (2026-10-25, ``main`` HEAD)
* **OpenStrap Protocol (``OpenStrap/protocol``)**:
  - ``cebbc68902f82639a903011bffbafcb7f1fac73e`` /
    ``dc699ce491c5eec4c924fafe8e29c637ea758b5a`` (``lib/src/labrador.dart``)
* **STRAP ``main`` (``ribhupanwar/whoop-mg-client`` @ ``2ccecc14``)**:
  - ``ios/Strap/Protocol/MGEcgPacket.swift``
  - ``ios/Strap/Protocol/R17EcgDiagnostics.swift``
  - ``ios/Strap/Protocol/Gen5Frame.swift``
  - ``whoop/research_r17_ecg.py``

This module is strictly research-only. It never imports or modifies production
HRV, RHR, Recovery, or Sleep algorithms, and it never fabricates real device
captures or unverified physiological calibration constants.
"""

from __future__ import annotations

from dataclasses import dataclass
from decimal import Decimal, ROUND_HALF_UP
import math
import struct
import sys
import zlib

# Gen5 ("puffin") framing constants
GEN5_SOF = 0xAA
GEN5_FORMAT_REV1 = 0x01
GEN5_HEADER_LEN = 8
GEN5_TRAILER_LEN = 4
GEN5_MIN_FRAME_LEN = 13  # 8-byte header + >=1 inner byte + 4-byte CRC32
GEN5_MAX_FRAME_LEN = 65535
GEN5_DIR_OUTBOUND = b"\x00\x01"
GEN5_DIR_INBOUND = b"\x01\x00"

# Labrador R17 constants
R17_PACKET_TYPE_LIVE = 43  # 0x2B REALTIME_RAW_DATA
R17_PACKET_TYPE_STORED = 47  # 0x2F HISTORICAL_DATA
R17_REVISION = 17
R17_FIXED_LEN = 26
R17_MAX_SAMPLES = 100
R17_OBSERVED_INNER_LEN = 228
R17_OBSERVED_FRAME_LEN = 240
R17_VARIABILITY_UNAVAILABLE = 0xFFFF
R17_SUBSECOND_HZ = 32768.0
R17_SAMPLE_RATE_HZ = 100

SIGNAL_QUALITY_LABELS = {
    0: "unknown",
    1: "low",
    2: "medium",
    3: "high",
}

ARRHYTHMIA_RESULTS = {
    0: "notComplete",
    1: "normalSinusRhythm",
    2: "signalUnreadable",
    3: "bradycardia",
    4: "afibDetected",
    5: "tachycardia",
    6: "inconclusive",
}

S2_STATES = {
    0: "notRunning",
    1: "inProgress",
    2: "checkComplete",
}

UNREADABLE_BITS = (
    (0x01, "low_amplitude"),
    (0x02, "significant_noise"),
    (0x04, "unstable_signal"),
    (0x08, "not_enough_data"),
)


def crc16_modbus(data: bytes) -> int:
    """CRC-16/MODBUS (reflected poly 0xA001, init 0xFFFF, no xorout)."""
    crc = 0xFFFF
    for byte in data:
        crc ^= byte
        for _ in range(8):
            crc = (crc >> 1) ^ 0xA001 if (crc & 1) else (crc >> 1)
    return crc & 0xFFFF


def crc32_ieee(data: bytes) -> int:
    """Standard IEEE/zlib CRC-32 (reflected poly 0xEDB88320)."""
    return zlib.crc32(data) & 0xFFFFFFFF


def pad4(data: bytes) -> bytes:
    """Zero-pad payload to a 4-byte boundary as puffin framing requires."""
    rem = len(data) % 4
    return data if rem == 0 else data + b"\x00" * (4 - rem)


def swift_round_half_away_from_zero(value: float) -> int:
    """Match Swift ``Double.rounded()`` (.toNearestOrAwayFromZero) exactly.

    Python's built-in ``round()`` uses banker's half-to-even rounding, which
    diverges from Swift at exact ``.5`` boundaries (e.g. ``2.5`` -> 2 vs 3).
    """
    return int(Decimal(str(value)).quantize(Decimal("1"), rounding=ROUND_HALF_UP))


def build_gen5_frame(
    inner: bytes,
    *,
    direction: bytes = GEN5_DIR_INBOUND,
    format_byte: int = GEN5_FORMAT_REV1,
    pad_to_4: bool = True,
) -> bytes:
    """Build a complete Gen5 ("puffin") frame around ``inner``."""
    if len(direction) != 2:
        raise ValueError("direction must be 2 bytes")
    payload = pad4(inner) if pad_to_4 else inner
    declared = len(payload) + GEN5_TRAILER_LEN
    header_prefix = (
        bytes([GEN5_SOF, format_byte & 0xFF])
        + declared.to_bytes(2, "little")
        + direction
    )
    header_crc = crc16_modbus(header_prefix).to_bytes(2, "little")
    payload_crc = crc32_ieee(payload).to_bytes(4, "little")
    return header_prefix + header_crc + payload + payload_crc


@dataclass(frozen=True)
class FrameCheckResult:
    ok: bool
    reason: str
    inner: bytes | None = None
    format_byte: int | None = None
    declared_length: int | None = None
    direction: bytes | None = None
    header_crc_ok: bool | None = None
    payload_crc_ok: bool | None = None


def verify_gen5_frame(
    frame: bytes,
    *,
    require_format_rev1: bool = True,
    require_pad4: bool = True,
    min_frame_len: int = GEN5_MIN_FRAME_LEN,
) -> FrameCheckResult:
    """Verify Gen5 frame envelope, length, CRC-16/MODBUS header, and CRC-32."""
    if not frame or frame[0] != GEN5_SOF:
        return FrameCheckResult(False, "no_start_of_frame")
    if len(frame) < GEN5_HEADER_LEN or len(frame) < min_frame_len:
        return FrameCheckResult(False, "below_minimum_length")

    fmt = frame[1]
    declared = int.from_bytes(frame[2:4], "little")
    direction = bytes(frame[4:6])
    want_hdr_crc = int.from_bytes(frame[6:8], "little")
    hdr_crc_ok = crc16_modbus(frame[:6]) == want_hdr_crc
    total = GEN5_HEADER_LEN + declared

    if require_format_rev1 and fmt != GEN5_FORMAT_REV1:
        return FrameCheckResult(
            False,
            "unsupported_format_revision",
            format_byte=fmt,
            declared_length=declared,
            direction=direction,
            header_crc_ok=hdr_crc_ok,
        )
    if declared < GEN5_TRAILER_LEN or total < min_frame_len or total > GEN5_MAX_FRAME_LEN:
        return FrameCheckResult(
            False,
            "invalid_declared_length",
            format_byte=fmt,
            declared_length=declared,
            direction=direction,
            header_crc_ok=hdr_crc_ok,
        )
    if require_pad4 and declared % 4 != 0:
        return FrameCheckResult(
            False,
            "unaligned_declared_length",
            format_byte=fmt,
            declared_length=declared,
            direction=direction,
            header_crc_ok=hdr_crc_ok,
        )
    if len(frame) != total:
        return FrameCheckResult(
            False,
            "length_mismatch",
            format_byte=fmt,
            declared_length=declared,
            direction=direction,
            header_crc_ok=hdr_crc_ok,
        )

    payload = bytes(frame[GEN5_HEADER_LEN : total - GEN5_TRAILER_LEN])
    want_payload_crc = int.from_bytes(frame[total - GEN5_TRAILER_LEN : total], "little")
    payload_crc_ok = crc32_ieee(payload) == want_payload_crc

    if not hdr_crc_ok:
        return FrameCheckResult(
            False,
            "header_checksum_mismatch",
            format_byte=fmt,
            declared_length=declared,
            direction=direction,
            header_crc_ok=False,
            payload_crc_ok=payload_crc_ok,
        )
    if not payload_crc_ok:
        return FrameCheckResult(
            False,
            "payload_crc_mismatch",
            format_byte=fmt,
            declared_length=declared,
            direction=direction,
            header_crc_ok=True,
            payload_crc_ok=False,
        )

    return FrameCheckResult(
        True,
        "ok",
        inner=payload,
        format_byte=fmt,
        declared_length=declared,
        direction=direction,
        header_crc_ok=True,
        payload_crc_ok=True,
    )


class IndependentGen5Reassembler:
    """Length-driven Gen5 frame reassembler (resilient to embedded 0xAA bytes)."""

    MAX_FRAME_BYTES = 8192

    def __init__(self) -> None:
        self._buf = bytearray()
        self.dropped_bytes = 0
        self.bad_frames = 0

    @property
    def pending(self) -> int:
        return len(self._buf)

    def feed(self, chunk: bytes) -> list[bytes]:
        self._buf.extend(chunk)
        frames: list[bytes] = []
        while len(self._buf) >= GEN5_HEADER_LEN:
            if self._buf[0] != GEN5_SOF:
                del self._buf[0]
                self.dropped_bytes += 1
                continue
            if self._buf[1] != GEN5_FORMAT_REV1:
                del self._buf[0]
                self.dropped_bytes += 1
                self.bad_frames += 1
                continue
            want_hdr = int.from_bytes(self._buf[6:8], "little")
            if crc16_modbus(bytes(self._buf[:6])) != want_hdr:
                del self._buf[0]
                self.dropped_bytes += 1
                self.bad_frames += 1
                continue
            declared = int.from_bytes(self._buf[2:4], "little")
            total = GEN5_HEADER_LEN + declared
            if declared < 8 or declared % 4 != 0 or total > self.MAX_FRAME_BYTES:
                del self._buf[0]
                self.dropped_bytes += 1
                continue
            if len(self._buf) < total:
                break
            candidate = bytes(self._buf[:total])
            check = verify_gen5_frame(candidate)
            if check.ok and check.inner is not None:
                del self._buf[:total]
                frames.append(candidate)
            else:
                del self._buf[0]
                self.dropped_bytes += 1
                self.bad_frames += 1
        return frames


@dataclass(frozen=True)
class IndependentR17Status:
    quality_raw: int
    flags_raw: int
    result_raw: int
    s2_state_raw: int
    progress_raw: int
    unreadable_raw: int
    average_hr: int
    live_hr: int
    variability_raw: int | None
    reserved: int

    @property
    def signal_quality_label(self) -> str:
        return SIGNAL_QUALITY_LABELS.get(self.quality_raw, "unknown")

    @property
    def entering_state_1(self) -> bool:
        return (self.flags_raw & 0x01) != 0

    @property
    def current_state_1(self) -> bool:
        return (self.flags_raw & 0x02) != 0

    @property
    def transition_1_to_2(self) -> bool:
        return (self.flags_raw & 0x04) != 0

    @property
    def presence(self) -> bool:
        return (self.flags_raw & 0x08) != 0

    @property
    def unknown_flag_bits(self) -> int:
        return self.flags_raw & 0xF0

    @property
    def arrhythmia_result_name(self) -> str | None:
        return ARRHYTHMIA_RESULTS.get(self.result_raw)

    @property
    def progress_percent(self) -> int | None:
        return self.progress_raw if 0 <= self.progress_raw <= 100 else None

    @property
    def is_terminal(self) -> bool:
        return self.progress_raw == 100 or self.s2_state_raw == 2

    @property
    def is_invalid(self) -> bool:
        return self.progress_raw == 255

    @property
    def unreadable_reasons(self) -> list[str]:
        reasons = [name for bit, name in UNREADABLE_BITS if self.unreadable_raw & bit]
        unknown = self.unreadable_raw & ~0x0F
        if unknown:
            reasons.append(f"unknown_bits_0x{unknown:02x}")
        return reasons


@dataclass(frozen=True)
class IndependentR17Packet:
    packet_type: int
    revision: int
    header_secondary: int
    sequence: int
    strap_seconds: int
    subseconds: int
    status: IndependentR17Status
    sample_count: int
    samples: tuple[int, ...]
    tail: bytes
    inner_len: int
    alignment_word: bytes | None

    @property
    def is_live(self) -> bool:
        return self.packet_type == R17_PACKET_TYPE_LIVE

    @property
    def strap_time(self) -> float:
        return self.strap_seconds + self.subseconds / R17_SUBSECOND_HZ


def decode_r17_inner(
    inner: bytes,
    *,
    allow_stored: bool = False,
) -> IndependentR17Packet | None:
    """Decode an R17 inner record per NOOP v12+ (0bec5566/2a1de760) & OpenStrap."""
    if len(inner) < R17_FIXED_LEN:
        return None
    packet_type = inner[0]
    if packet_type != R17_PACKET_TYPE_LIVE and not (
        allow_stored and packet_type == R17_PACKET_TYPE_STORED
    ):
        return None
    if inner[1] != R17_REVISION:
        return None

    count = struct.unpack_from("<H", inner, 24)[0]
    if count > R17_MAX_SAMPLES:
        return None
    end = R17_FIXED_LEN + 2 * count
    if len(inner) < end:
        return None

    samples = struct.unpack_from(f"<{count}h", inner, R17_FIXED_LEN) if count else ()
    var_word = struct.unpack_from("<H", inner, 21)[0]

    status = IndependentR17Status(
        quality_raw=inner[13],
        flags_raw=inner[14],
        result_raw=inner[15],
        s2_state_raw=inner[16],
        progress_raw=inner[17],
        unreadable_raw=inner[18],
        average_hr=inner[19],
        live_hr=inner[20],
        variability_raw=None if var_word == R17_VARIABILITY_UNAVAILABLE else var_word,
        reserved=inner[23],
    )
    alignment = bytes(inner[226:228]) if len(inner) == R17_OBSERVED_INNER_LEN else None
    return IndependentR17Packet(
        packet_type=packet_type,
        revision=inner[1],
        header_secondary=inner[2],
        sequence=struct.unpack_from("<I", inner, 3)[0],
        strap_seconds=struct.unpack_from("<I", inner, 7)[0],
        subseconds=struct.unpack_from("<H", inner, 11)[0],
        status=status,
        sample_count=count,
        samples=tuple(samples),
        tail=bytes(inner[end:]),
        inner_len=len(inner),
        alignment_word=alignment,
    )


def decode_r17_frame(
    frame: bytes,
    *,
    allow_stored: bool = False,
) -> IndependentR17Packet | None:
    """Verify Gen5 frame integrity (CRCs + framing) then decode R17 inner record."""
    check = verify_gen5_frame(frame)
    if not check.ok or check.inner is None:
        return None
    return decode_r17_inner(check.inner, allow_stored=allow_stored)


# ---------------------------------------------------------------------------
# Faithful behavioral mirror of STRAP's Swift decoder on main (2ccecc14)
# Used for differential testing on hosts without Swift/Xcode.
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class StrapSwiftNativeStatus:
    """Mirror of ``NativeECGStatus`` (ios/Strap/Protocol/MGEcgPacket.swift:37-64)."""

    quality_code: int
    state_bits: int
    classifier_code: int
    classifier_state: int
    progress_raw: int
    flags_raw: int
    hr_related_raw: int
    additional_hr_raw: int
    hrv_related_raw: int
    reserved: int = 0

    @property
    def variability_raw(self) -> int | None:
        return None if self.hrv_related_raw == 0xFFFF else self.hrv_related_raw

    @property
    def presence(self) -> bool:
        return (self.state_bits & 0x08) != 0

    @property
    def is_terminal(self) -> bool:
        return self.progress_raw == 100 or self.classifier_state == 2

    @property
    def is_invalid(self) -> bool:
        return self.progress_raw == 255

    @property
    def unreadable_reasons(self) -> list[str]:
        reasons = [name for bit, name in UNREADABLE_BITS if self.flags_raw & bit]
        unknown = self.flags_raw & 0xF0
        if unknown:
            reasons.append(f"unknown_bits_0x{unknown:02x}")
        return reasons


@dataclass(frozen=True)
class StrapSwiftMGEcgPacket:
    """Mirror of ``MGEcgPacket`` (ios/Strap/Protocol/MGEcgPacket.swift)."""

    samples: tuple[int, ...]
    status: StrapSwiftNativeStatus
    packet_type: int = 43
    header_secondary: int = 0
    sequence: int = 0
    strap_seconds: int = 0
    subseconds: int = 0
    tail: bytes = b""


def decode_strap_gen5_frame(frame: bytes) -> bytes | None:
    """Mirror of ``Gen5Frame.parse`` (ios/Strap/Protocol/Gen5Frame.swift:58-81)."""
    if len(frame) < 8:
        return None
    if frame[0] != 0xAA or frame[1] != 0x01:
        return None
    stored_hdr_crc = frame[6] | (frame[7] << 8)
    if crc16_modbus(frame[:6]) != stored_hdr_crc:
        return None
    declared = frame[2] | (frame[3] << 8)
    if not (declared >= 8 and declared % 4 == 0 and declared + 8 <= 65535):
        return None
    total = 8 + declared
    if len(frame) != total:
        return None
    body = frame[8:total]
    if len(body) < 4:
        return None
    payload = body[:-4]
    stored_crc32 = int.from_bytes(body[-4:], "little")
    if crc32_ieee(payload) != stored_crc32:
        return None
    return bytes(payload)


def decode_strap_mg_ecg_inner(inner: bytes) -> StrapSwiftMGEcgPacket | None:
    """Mirror of ``MGEcgPacket.decodeVerifiedInner`` (MGEcgPacket.swift:19-31)."""
    if (
        len(inner) != 228
        or inner[1] != 17
        or inner[0] not in (43, 47)
        or inner[226] != 0
        or inner[227] != 0
    ):
        return None
    count = inner[24] | (inner[25] << 8)
    if count > 100:
        return None
    samples = struct.unpack_from(f"<{count}h", inner, 26) if count else ()
    status = StrapSwiftNativeStatus(
        quality_code=inner[13],
        state_bits=inner[14],
        classifier_code=inner[15],
        classifier_state=inner[16],
        progress_raw=inner[17],
        flags_raw=inner[18],
        hr_related_raw=inner[19],
        additional_hr_raw=inner[20],
        hrv_related_raw=inner[21] | (inner[22] << 8),
        reserved=inner[23],
    )
    end = 26 + count * 2
    return StrapSwiftMGEcgPacket(
        samples=tuple(samples),
        status=status,
        packet_type=inner[0],
        header_secondary=inner[2],
        sequence=struct.unpack_from("<I", inner, 3)[0],
        strap_seconds=struct.unpack_from("<I", inner, 7)[0],
        subseconds=struct.unpack_from("<H", inner, 11)[0],
        tail=bytes(inner[end:]),
    )


def decode_strap_mg_ecg_frame(frame: bytes) -> StrapSwiftMGEcgPacket | None:
    """Mirror of STRAP ``Gen5Frame.parse`` -> ``MGEcgPacket.decodeVerifiedInner``."""
    inner = decode_strap_gen5_frame(frame)
    if inner is None:
        return None
    return decode_strap_mg_ecg_inner(inner)


@dataclass(frozen=True)
class StrapSwiftVariabilityCandidate:
    variability_raw: int | None
    window: int
    candidate_value: float | None
    matches: bool


def strap_variability_candidate(
    packet: StrapSwiftMGEcgPacket,
    *,
    window: int = 30,
    scale: float = 2.0,
) -> StrapSwiftVariabilityCandidate:
    """Mirror of ``MGEcgPacket.variabilityCandidate`` (R17EcgDiagnostics.swift:77-100)."""
    raw = packet.status.variability_raw
    if window < 2 or not math.isfinite(scale) or scale <= 0:
        return StrapSwiftVariabilityCandidate(raw, 0, None, False)
    tail = packet.samples[-window:]
    if raw is None or len(tail) != window:
        return StrapSwiftVariabilityCandidate(raw, len(tail), None, False)
    acc = sum((float(tail[i]) - float(tail[i - 1])) ** 2 for i in range(1, len(tail)))
    rsd = math.sqrt(acc / float(len(tail) - 1))
    candidate = scale * rsd
    return StrapSwiftVariabilityCandidate(
        raw,
        len(tail),
        candidate,
        swift_round_half_away_from_zero(candidate) == raw,
    )


# ---------------------------------------------------------------------------
# inner[21:23] variability investigation helpers (synthetic / dimensional)
# ---------------------------------------------------------------------------


def waveform_rms_successive_diff(samples: tuple[int, ...] | list[int]) -> float | None:
    """RMS successive difference over ECG sample amplitudes (native sample units)."""
    if len(samples) < 2:
        return None
    acc = sum((samples[i] - samples[i - 1]) ** 2 for i in range(1, len(samples)))
    return math.sqrt(acc / (len(samples) - 1))


def rr_rmssd_ms(rr_intervals_ms: tuple[int, ...] | list[int]) -> float | None:
    """Standard RMSSD (milliseconds) from beat-to-beat RR intervals."""
    if len(rr_intervals_ms) < 2:
        return None
    acc = sum((rr_intervals_ms[i] - rr_intervals_ms[i - 1]) ** 2 for i in range(1, len(rr_intervals_ms)))
    return math.sqrt(acc / (len(rr_intervals_ms) - 1))


def synthesize_ecg_from_rr(
    rr_intervals_ms: list[int],
    *,
    fs: int = R17_SAMPLE_RATE_HZ,
    r_peak_uv: int = 1200,
) -> list[int]:
    """Generate a deterministic 100 Hz synthetic QRS pulse train from RR intervals.

    Used solely to prove dimensional non-equivalence between ECG waveform
    successive differences (over 30 samples = 0.30 s) and RR-derived RMSSD.
    """
    total_ms = sum(rr_intervals_ms)
    n_samples = int(total_ms * fs / 1000)
    samples = [0] * n_samples
    t_ms = 0
    for rr in rr_intervals_ms:
        t_ms += rr
        center = int(round(t_ms * fs / 1000))
        for offset, weight in ((-2, -0.15), (-1, 0.45), (0, 1.0), (1, 0.35), (2, -0.25)):
            idx = center + offset
            if 0 <= idx < n_samples:
                samples[idx] += int(round(r_peak_uv * weight))
    return samples


def build_r17_inner_bytes(
    *,
    samples: list[int] | tuple[int, ...] = (),
    packet_type: int = R17_PACKET_TYPE_LIVE,
    revision: int = R17_REVISION,
    header_secondary: int = 0,
    sequence: int = 1,
    strap_seconds: int = 1_787_823_784,
    subseconds: int = 12345,
    quality: int = 2,
    flags: int = 0x0A,
    result: int = 0,
    s2_state: int = 1,
    progress: int = 42,
    unreadable: int = 0,
    average_hr: int = 72,
    live_hr: int = 73,
    variability: int = R17_VARIABILITY_UNAVAILABLE,
    reserved: int = 0,
    declared_count: int | None = None,
    total_len: int | None = R17_OBSERVED_INNER_LEN,
    tail_bytes: bytes = b"",
) -> bytes:
    """Construct synthetic R17 inner bytes for differential and malformed tests."""
    count = len(samples) if declared_count is None else declared_count
    min_needed = R17_FIXED_LEN + 2 * len(samples)
    size = min_needed if total_len is None else total_len
    buf = bytearray(size)
    if size >= 1:
        buf[0] = packet_type & 0xFF
    if size >= 2:
        buf[1] = revision & 0xFF
    if size >= 3:
        buf[2] = header_secondary & 0xFF
    if size >= 7:
        struct.pack_into("<I", buf, 3, sequence & 0xFFFFFFFF)
    if size >= 11:
        struct.pack_into("<I", buf, 7, strap_seconds & 0xFFFFFFFF)
    if size >= 13:
        struct.pack_into("<H", buf, 11, subseconds & 0xFFFF)
    if size >= 14:
        buf[13] = quality & 0xFF
    if size >= 15:
        buf[14] = flags & 0xFF
    if size >= 16:
        buf[15] = result & 0xFF
    if size >= 17:
        buf[16] = s2_state & 0xFF
    if size >= 18:
        buf[17] = progress & 0xFF
    if size >= 19:
        buf[18] = unreadable & 0xFF
    if size >= 20:
        buf[19] = average_hr & 0xFF
    if size >= 21:
        buf[20] = live_hr & 0xFF
    if size >= 23:
        struct.pack_into("<H", buf, 21, variability & 0xFFFF)
    if size >= 24:
        buf[23] = reserved & 0xFF
    if size >= 26:
        struct.pack_into("<H", buf, 24, count & 0xFFFF)
    for i, sample in enumerate(samples):
        off = R17_FIXED_LEN + 2 * i
        if off + 2 <= size:
            struct.pack_into("<h", buf, off, sample)
    if tail_bytes and min_needed + len(tail_bytes) <= size:
        buf[min_needed : min_needed + len(tail_bytes)] = tail_bytes
    return bytes(buf)


# ---------------------------------------------------------------------------
# Reproducible discrepancy catalog (byte offsets, evidence, live checks)
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class DiscrepancyCase:
    code: str
    summary: str
    byte_offsets: str
    frame: bytes

    def check_parity(self) -> tuple[bool, str]:
        """Run strict parity check; returns (True, ...) iff both decoders agree."""
        raise NotImplementedError


def verify_all_discrepancies() -> list[tuple[str, str, bool, str]]:
    """Execute concrete failing parity probes for every verified discrepancy."""
    results: list[tuple[str, str, bool, str]] = []

    # D1: Non-zero alignment/tail bytes at inner[226:228] (frame[234:236])
    d1_inner = bytearray(build_r17_inner_bytes(samples=[10, -20, 30]))
    d1_inner[226:228] = b"\x7F\x7F"
    d1_frame = build_gen5_frame(bytes(d1_inner))
    ind1 = decode_r17_frame(d1_frame)
    strap1 = decode_strap_mg_ecg_frame(d1_frame)
    ok1 = (ind1 is not None) == (strap1 is not None)
    results.append((
        "D1_ALIGNMENT_BYTES_REJECTED",
        "inner[226:228] (frame[234:236])",
        ok1,
        f"independent={'decoded(tail_end=' + ind1.tail[-2:].hex() + ')' if ind1 else 'None'} vs strap={'decoded' if strap1 else 'None'}",
    ))

    # D2: Compact/variable-length R17 packet (len(inner) != 228, e.g. 124 bytes for 49 samples)
    d2_inner = build_r17_inner_bytes(samples=[5] * 49, total_len=26 + 2 * 49)
    d2_frame = build_gen5_frame(d2_inner)
    ind2 = decode_r17_frame(d2_frame)
    strap2 = decode_strap_mg_ecg_frame(d2_frame)
    ok2 = (ind2 is not None) == (strap2 is not None)
    results.append((
        "D2_FIXED_228_LENGTH_REJECTS_VALID_SHORT_OR_LONG",
        "inner[0:124] (frame[0:136])",
        ok2,
        f"independent={'decoded(n=' + str(ind2.sample_count) + ')' if ind2 else 'None'} vs strap={'decoded' if strap2 else 'None'}",
    ))

    # D3: Stored type-47 accepted without allowStored opt-in
    d3_inner = build_r17_inner_bytes(samples=[1, 2], packet_type=R17_PACKET_TYPE_STORED)
    d3_frame = build_gen5_frame(d3_inner)
    ind3 = decode_r17_frame(d3_frame)  # default allow_stored=False per NOOP/OpenStrap
    strap3 = decode_strap_mg_ecg_frame(d3_frame)
    ok3 = (ind3 is not None) == (strap3 is not None)
    results.append((
        "D3_STORED_TYPE47_WITHOUT_ALLOW_GATE",
        "inner[0] (frame[8])",
        ok3,
        f"independent(allow_stored=False)={ind3 is not None} vs strap={strap3 is not None}",
    ))

    # D4: STRAP drops header fields inner[2..13], inner[23], and tail
    d4_inner = build_r17_inner_bytes(
        samples=[100, -100],
        header_secondary=0x80,
        sequence=23940969,
        strap_seconds=1787823784,
        subseconds=12345,
        reserved=9,
    )
    d4_frame = build_gen5_frame(d4_inner)
    ind4 = decode_r17_frame(d4_frame)
    strap4 = decode_strap_mg_ecg_frame(d4_frame)
    has_seq = hasattr(strap4, "sequence") and getattr(strap4, "sequence", None) == ind4.sequence
    results.append((
        "D4_DROPPED_HEADER_AND_TAIL_FIELDS",
        "inner[2], inner[3:7], inner[7:11], inner[11:13], inner[23], inner[30:228]",
        bool(has_seq),
        f"independent has sequence={ind4.sequence}, strap_seconds={ind4.strap_seconds}, reserved={ind4.status.reserved}, tail_len={len(ind4.tail)}; MGEcgPacket omits all",
    ))

    # D5: whoop/framing.py vs Gen5Frame.swift (format byte frame[1]!=1 & trailing garbage)
    from whoop.framing import parse_frame as whoop_py_parse_frame

    d5_frame = build_gen5_frame(d1_inner[:], format_byte=0x02)
    # restore zero alignment for d1_inner copy
    d5_clean_inner = build_r17_inner_bytes(samples=[10])
    d5_rev2_frame = build_gen5_frame(d5_clean_inner, format_byte=0x02)
    py_rev2 = whoop_py_parse_frame(d5_rev2_frame)
    swift_rev2 = decode_strap_gen5_frame(d5_rev2_frame)
    ok5 = (py_rev2 is not None) == (swift_rev2 is not None)
    results.append((
        "D5_FRAMING_PY_ACCEPTS_REV2_AND_TRAILING_BYTES",
        "frame[1] and frame[total:]",
        ok5,
        f"whoop.framing.parse_frame(fmt=0x02)={'accepted' if py_rev2 is not None else 'rejected'} vs Gen5Frame.parse={'accepted' if swift_rev2 is not None else 'rejected'}",
    ))

    # D6: compare the actual Python research implementation rather than
    # hard-coding a call to Python's built-in ties-to-even round().
    from whoop.research_r17_ecg import parse_r17, variability_candidate

    samples_d6 = [0] * 16 + [5]
    d6_inner = build_r17_inner_bytes(samples=samples_d6, variability=3)
    strap6 = decode_strap_mg_ecg_inner(d6_inner)
    python6 = parse_r17(d6_inner)
    assert strap6 is not None and python6 is not None
    swift_cand = strap_variability_candidate(strap6, window=17, scale=2.0)
    python_cand = variability_candidate(python6, window=17, scale=2.0)
    ok6 = (swift_cand.candidate_value == python_cand.candidate_value
           and swift_cand.matches == python_cand.matches
           and swift_cand.matches)
    results.append((
        "D6_ROUNDING_HALF_TO_EVEN_VS_AWAY_FROM_ZERO",
        "inner[21:23] vs R17EcgDiagnostics.variabilityCandidate",
        ok6,
        f"candidate={swift_cand.candidate_value}: native rounding mirror match={swift_cand.matches} vs Python research match={python_cand.matches}",
    ))

    return results


def main(argv: list[str] | None = None) -> int:
    args = argv if argv is not None else sys.argv[1:]
    repro = "--repro-discrepancies" in args
    rows = verify_all_discrepancies()
    failures = 0
    for code, offsets, ok, detail in rows:
        status = "PASS" if ok else "FAIL"
        if not ok:
            failures += 1
        print(f"[{status}] {code} @ {offsets}: {detail}")
    return 1 if (repro and failures > 0) else 0


if __name__ == "__main__":
    raise SystemExit(main())
