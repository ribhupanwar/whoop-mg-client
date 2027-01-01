"""Pinned 50.41.1.0 R22 activity-side raw evidence, not sport classification."""
from dataclasses import dataclass
import struct


@dataclass(frozen=True)
class FirmwareActivityWireReference:
    tag: int
    context_word_raw: int
    mirror_word_raw: int | None
    context_state_raw: int
    gait_code_raw: int | None
    cadence_word_raw: int | None
    axis_counters_raw: tuple[int, ...]

    @property
    def mirror_matches(self) -> bool | None:
        return None if self.mirror_word_raw is None else self.mirror_word_raw == self.context_word_raw

    @property
    def cadence_high_byte_zero(self) -> bool | None:
        return None if self.cadence_word_raw is None else self.cadence_word_raw <= 0xff


def read_verified_inner(inner: bytes) -> FirmwareActivityWireReference | None:
    """CRC verification is the caller's responsibility; never reject on mismatch."""
    if len(inner) != 176 or inner[:2] != b"\x2f\x16" or inner[14] != 0:
        return None
    b = inner[13:]

    def u16(offset: int) -> int:
        return struct.unpack_from("<H", b, offset)[0]

    if b[0] == 4:
        return FirmwareActivityWireReference(4, u16(126), u16(146), b[150], None, None, ())
    if b[0] == 6:
        return FirmwareActivityWireReference(6, u16(2), None, b[158], b[4], u16(159), tuple(b[155:158]))
    return None


def reference_axis_counter(previous_output: tuple[int, ...], current: tuple[int, ...]) -> int:
    """Model the observed UDIV/MUL sign-bit loop, only with the actual prior buffer.

    Previous output need not be the last transmitted tag-6 packet. Never infer
    prior contents from a timestamp, another tag, or the current samples.
    """
    if (len(previous_output) != 25 or len(current) != 25 or
            any(not -32768 <= v <= 32767 for v in (*previous_output, *current))):
        raise ValueError("expected two 25-element signed int16 arrays")
    mask = 0xffffffff
    reference = (sum(previous_output) & mask) // 25
    previous = 0
    count = 0
    for value in current:
        centered = (value - reference) & mask
        count = (count + (((previous * centered) & mask) >> 31)) & 0xff
        previous = centered
    return count
