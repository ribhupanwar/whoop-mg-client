"""Frame envelope and length-based reassembly.

Gen4 header (4 bytes): [0xAA][u16 declared LE][crc8 over the two size bytes]
Gen5 header (8 bytes): [0xAA][0x01][u16 declared LE][dir marker x2][crc16-modbus LE over bytes 0:6]

Both: declared = len(inner padded to a multiple of 4) + 4, and the frame ends
with a u32 LE CRC32 over that padded inner.

The direction marker differs by sender: host->strap is [0x00, 0x01], strap->host
is [0x01, 0x00]. Inbound frames must never be validated against the outbound
marker, or nearly every real notification gets rejected.
"""

from dataclasses import dataclass

from .crc import crc8, crc16_modbus, crc32
from .gatt import SOF

OUTBOUND_MARKER = b"\x00\x01"
INBOUND_MARKER = b"\x01\x00"


@dataclass(frozen=True)
class BandProfile:
    name: str
    header_len: int
    size_offset: int

    def total_len(self, declared: int) -> int:
        return self.header_len + declared

    def valid_declared_len(self, declared: int) -> bool:
        # Match the streaming and native format-1 envelope bound. A valid
        # checksum must not make an oversized frame acceptable offline.
        if declared < 4 or self.total_len(declared) > 65535:
            return False
        return self.name != "gen5" or (declared >= 8 and declared % 4 == 0)

    def declared_len(self, frame: bytes) -> int:
        return frame[self.size_offset] | (frame[self.size_offset + 1] << 8)

    def header_valid(self, frame: bytes) -> bool:
        if len(frame) < self.header_len:
            return False
        if self.name == "gen4":
            return frame[3] == crc8(frame[1:3])
        want = frame[6] | (frame[7] << 8)
        return crc16_modbus(frame[0:6]) == want

    def build_header(self, declared: int) -> bytes:
        if self.name == "gen4":
            size = declared.to_bytes(2, "little")
            return bytes([SOF]) + size + bytes([crc8(size)])
        head = bytearray(8)
        head[0] = SOF
        head[1] = 0x01
        head[2:4] = declared.to_bytes(2, "little")
        head[4:6] = OUTBOUND_MARKER
        head[6:8] = crc16_modbus(bytes(head[0:6])).to_bytes(2, "little")
        return bytes(head)


GEN4_PROFILE = BandProfile("gen4", 4, 1)
GEN5_PROFILE = BandProfile("gen5", 8, 2)


def pad_inner(inner: bytes) -> bytes:
    remainder = len(inner) % 4
    return inner if remainder == 0 else inner + b"\x00" * (4 - remainder)


def build_frame(inner: bytes, profile: BandProfile = GEN5_PROFILE) -> bytes:
    padded_size = (len(inner) + 3) & ~3
    declared = padded_size + 4
    if not profile.valid_declared_len(declared):
        raise ValueError("Invalid frame length")
    padded = pad_inner(inner)
    return profile.build_header(declared) + padded + crc32(padded).to_bytes(4, "little")


def parse_frame(frame: bytes, profile: BandProfile = GEN5_PROFILE) -> bytes | None:
    """Return the unpadded-significant inner payload, or None if the frame is bad.

    Padding is left intact; record decoders index fixed offsets and expect it.
    """
    if len(frame) < profile.header_len or frame[0] != SOF:
        return None
    if profile.name == "gen5" and frame[1] != 0x01:
        return None
    if not profile.header_valid(frame):
        return None
    declared = profile.declared_len(frame)
    if not profile.valid_declared_len(declared):
        return None
    if len(frame) != profile.total_len(declared):
        return None
    body = frame[profile.header_len : profile.total_len(declared)]
    inner, tail = body[:-4], body[-4:]
    if int.from_bytes(tail, "little") != crc32(inner):
        return None
    return inner


@dataclass(frozen=True)
class ReassembledFrame:
    """CRC-valid inner plus the original Gen5 direction marker.

    The marker is transport evidence, not device authentication. Gen4 has no
    direction field; unknown markers are retained for forensic compatibility.
    """

    inner: bytes
    direction_marker: bytes | None

    @property
    def wire_direction(self) -> str:
        if self.direction_marker == INBOUND_MARKER:
            return "inbound"
        if self.direction_marker == OUTBOUND_MARKER:
            return "outbound"
        return "not_applicable" if self.direction_marker is None else "unknown"


class FrameReassembler:
    """Accumulates BLE notification chunks and yields complete frames.

    Resassembly is driven by the declared length, never by scanning for 0xAA.
    Sensor payloads are full of 0xAA bytes and BLE splits land on them, so an
    SOF-triggered resync would shred records.
    """

    def __init__(self, profile: BandProfile = GEN5_PROFILE) -> None:
        self.profile = profile
        self._buffer = bytearray()
        self.dropped_bytes = 0
        self.bad_frames = 0
        self.unsupported_format_headers = 0
        self.quarantined_format2_frames = 0
        self.quarantined_format2_bytes = 0
        self.format2_partial_timeouts = 0
        self._format2_started_at: float | None = None

    def feed(self, chunk: bytes, *, now: float | None = None) -> list[bytes]:
        """Compatibility API; retain existing payload and acceptance semantics."""
        return [frame.inner for frame in self.feed_with_metadata(chunk, now=now)]

    def feed_with_metadata(self, chunk: bytes, *, now: float | None = None) -> list[ReassembledFrame]:
        """Preserve CRC-checked direction; apply the same quarantine in both APIs."""
        # The live caller supplies monotonic time. Offline replay may omit it
        # to remain deterministic and retain an incomplete tail as pending.
        # Match the native timeout for a recognized but stalled AA02 envelope.
        if (now is not None and self._format2_started_at is not None
                and now - self._format2_started_at >= 12.0):
            self.dropped_bytes += len(self._buffer)
            self.bad_frames += 1
            self.unsupported_format_headers += 1
            self.format2_partial_timeouts += 1
            self._buffer.clear()
            self._format2_started_at = None
        self._buffer.extend(chunk)
        frames: list[ReassembledFrame] = []
        while True:
            if len(self._buffer) < self.profile.header_len:
                break
            if self._buffer[0] != SOF:
                # Only resync when the head is not a plausible frame start.
                del self._buffer[0]
                self.dropped_bytes += 1
                continue
            # A complete inbound AA02 envelope uses the same bounded length
            # and both checksums as AA01 (firmware writer at file 0x4a558).
            # Quarantine it atomically; its opaque body can contain AA01-like
            # byte sequences that must never reach history or command routes.
            if (self.profile.name == "gen5" and self._buffer[1] == 0x02
                    and self._buffer[4:6] == INBOUND_MARKER
                    and self.profile.header_valid(self._buffer)):
                declared = self.profile.declared_len(self._buffer)
                if self.profile.valid_declared_len(declared):
                    total = self.profile.total_len(declared)
                    if len(self._buffer) < total:
                        if self._format2_started_at is None:
                            self._format2_started_at = now
                        break
                    self._format2_started_at = None
                    body = self._buffer[self.profile.header_len:total - 4]
                    stored = int.from_bytes(self._buffer[total - 4:total], "little")
                    if crc32(body) == stored:
                        del self._buffer[:total]
                        self.unsupported_format_headers += 1
                        self.quarantined_format2_frames += 1
                        self.quarantined_format2_bytes += total
                        self.dropped_bytes += total
                        self.bad_frames += 1
                        continue
                    # The CRC failed: do not trust the advertised boundary.
            if self.profile.name == "gen5" and self._buffer[1] != 0x01:
                # Other unknown formats (or an invalid AA02 candidate) do
                # not establish trustworthy length semantics. Resync as before.
                if self.profile.header_valid(self._buffer):
                    self.unsupported_format_headers += 1
                del self._buffer[0]
                self.dropped_bytes += 1
                self.bad_frames += 1
                continue
            if not self.profile.header_valid(self._buffer):
                del self._buffer[0]
                self.dropped_bytes += 1
                self.bad_frames += 1
                continue
            declared = self.profile.declared_len(self._buffer)
            total = self.profile.total_len(declared)
            if not self.profile.valid_declared_len(declared):
                del self._buffer[0]
                self.dropped_bytes += 1
                continue
            if len(self._buffer) < total:
                break
            candidate = bytes(self._buffer[:total])
            inner = parse_frame(candidate, self.profile)
            if inner is None:
                del self._buffer[0]
                self.dropped_bytes += 1
                self.bad_frames += 1
                continue
            del self._buffer[:total]
            marker = candidate[4:6] if self.profile.name == "gen5" else None
            frames.append(ReassembledFrame(inner, marker))
        return frames

    @property
    def pending(self) -> int:
        return len(self._buffer)
