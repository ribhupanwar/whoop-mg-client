"""Research-only parser for NOOP's observed 88-byte WHOOP 5 v26 wire frame.

This is NOT STRAP's 76-byte inner Gen5V26Record layout. Never feed the
two layouts into each other's decoder. Requires a CRC-validated complete frame
from the caller. No optical ADC calibration or HR/SpO2 scoring.
Reference: Samirad-code/noop-whoop docs/BLE_REVERSE_ENGINEERING.md,
WHOOP 5 v26 section (long-corpus correction: channel at frame[21],
NOT frame[12]). Firmware and format provenance must be retained.
"""
from dataclasses import dataclass
import struct


@dataclass(frozen=True)
class NoopV26Evidence:
    unix: int
    channel: int
    samples_raw: tuple[int, ...]
    counter: int


def parse_noop_v26_frame(frame: bytes, *, crc_validated: bool = False) -> NoopV26Evidence | None:
    """Only accept caller-verified complete 88-byte type-47/v26 wire frames."""
    if not crc_validated or len(frame) != 88:
        return None
    if frame[0] != 0xAA or frame[8] != 47 or frame[9] != 26:
        return None
    channel = frame[21]
    if not 1 <= channel <= 26:
        return None
    unix = struct.unpack_from("<I", frame, 15)[0]
    if not 1_500_000_000 <= unix <= 4_102_444_800:
        return None
    samples = struct.unpack_from("<24h", frame, 27)
    return NoopV26Evidence(unix=unix, channel=channel,
                           samples_raw=samples, counter=frame[11])
