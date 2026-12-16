"""Independent research reader of the canonical complete R26 wire frame.

The legacy module filename is retained. The earlier channel/24-sample
interpretation from an outdated NOOP fork is superseded by the canonical
protocol: wire 21..22 is the burst word, wire 23..26 the anchor, and wire
27..74 holds 24 adjacent deltas. There is only one record layout; 88 is
the envelope plus 76 inner bytes plus the CRC trailer.

Always verify framing and both CRCs; no caller assertion is a substitute.
The reconstruction is transmitted ADC evidence, not calibrated PPG or HR.
"""
from dataclasses import dataclass
import struct

from whoop.framing import parse_frame


@dataclass(frozen=True)
class V26WireEvidence:
    inner: bytes
    record_index: int
    unix: int
    subsecond_raw: int
    flags_raw: int
    burst_counter: int
    anchor_bits: int
    anchor: int
    deltas: tuple[int, ...]
    samples: tuple[int, ...]
    first_ambiguous_index: int | None
    motion_bits: int
    optical_status_raw: int
    band_state_raw: int
    morphology_raw: int
    padding_raw: int


def parse_v26_wire(frame: bytes) -> V26WireEvidence | None:
    """Return exact metadata, raw deltas and unambiguous prefix of one frame."""
    if len(frame) != 88:
        return None
    inner = parse_frame(frame)
    if inner is None or len(inner) != 76 or inner[:2] != b"\x2f\x1a":
        return None

    def u16(offset):
        return int.from_bytes(frame[offset:offset+2], "little")

    def u32(offset):
        return int.from_bytes(frame[offset:offset+4], "little")

    bits = u32(23)
    lower = bits & 0xfffff
    extension = bits >> 20
    if extension != 0 and not (extension == 0xfff and lower >= 0x80000):
        return None
    anchor = lower - 0x100000 if lower >= 0x80000 else lower
    deltas = struct.unpack_from("<24h", frame, 27)
    samples = [anchor]
    ambiguous = None
    for index, delta in enumerate(deltas, start=1):
        if delta in (-32768, 32767):
            ambiguous = index
            break
        samples.append(samples[-1] + delta)

    return V26WireEvidence(
        inner=inner, record_index=u32(11), unix=u32(15),
        subsecond_raw=u16(19), flags_raw=frame[10],
        burst_counter=u16(21), anchor_bits=bits, anchor=anchor,
        deltas=deltas, samples=tuple(samples),
        first_ambiguous_index=ambiguous, motion_bits=u32(75),
        optical_status_raw=u16(79), band_state_raw=frame[81],
        morphology_raw=frame[82], padding_raw=frame[83],
    )
