"""Pinned 50.41 step-counter selector reference; not a sport classifier."""
from dataclasses import dataclass
import math
import struct

MODEL_SHAPE = (51, 32, 32, 1)


def f32(value: float) -> float:
    return struct.unpack('<f', struct.pack('<f', value))[0]


@dataclass(frozen=True)
class Selection:
    smoothed_score: float
    first_branch: bool
    counter: int


def select(previous_counter: int, first_count: int, second_count: int,
           previous_smoothed: float, *, raw_score: float | None = None,
           held_score: float | None = None) -> Selection:
    """Exactly one supplied score path, after upstream gating; no model inference.

    Float32-shaped arithmetic, not bit-exact FMA parity. The hold path does
    not update the smoothed state.
    """
    if (raw_score is None) == (held_score is None):
        raise ValueError('provide exactly one score path')
    for x in (previous_counter, first_count, second_count):
        if not isinstance(x, int) or not 0 <= x <= 65535:
            raise ValueError('expected uint16 count')
    if not all(math.isfinite(x) and 0 <= x <= 1 for x in
               (previous_smoothed, raw_score if raw_score is not None else held_score)):
        raise ValueError('expected finite score in [0, 1]')
    prev = f32(previous_smoothed)
    if raw_score is not None:
        alpha = f32(0.7)
        smoothed = f32(f32(f32(1 - alpha) * f32(raw_score)) + alpha * prev)
        score = smoothed
    else:
        smoothed, score = prev, f32(held_score)
    first = score > f32(0.24)
    return Selection(smoothed, first, (previous_counter + (first_count if first else second_count)) & 65535)


@dataclass(frozen=True)
class WireRoute:
    selected: int
    alternate: int
    flag: int
    cadence_word: int
    gait: int

    @property
    def context_counter(self) -> int | None:
        if self.flag == 16:
            return self.alternate
        return self.selected if self.flag == 0 and self.alternate == 0 else None

    @property
    def model_counter(self) -> int | None:
        return self.selected if self.flag == 16 else None

    @property
    def layout_matches(self) -> bool:
        return (self.flag in (0, 16) and (self.flag != 0 or self.alternate == 0)
                and self.cadence_word <= 255 and self.gait in (0, 1, 2, 255))


def read_verified_inner(inner: bytes) -> WireRoute | None:
    """Caller supplies CRC-verified R18. Contradictions remain raw observations."""
    if len(inner) != 112 or inner[:2] != b'\x2f\x12':
        return None
    selected, cadence, alternate = struct.unpack_from('<HHH', inner, 49)
    return WireRoute(selected, alternate, inner[56], cadence, inner[55])
