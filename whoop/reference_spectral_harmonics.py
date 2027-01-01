"""Bounded offline comparison to the pinned 50.41.1.0 spectral helpers.

The input is an internal spectral coordinate, not a measured cadence or HR.
Do not use these functions to infer R28 layout, identify a sport, or score.
"""
from dataclasses import dataclass
import math
import struct
from typing import Sequence

BIN_SCALE = 375 / 512
HISTORY_SIZE = 21


def f32(value: float) -> float:
    return struct.unpack('<f', struct.pack('<f', value))[0]


FOUR_THIRDS = struct.unpack('<f', bytes.fromhex('abaaaa3f'))[0]
HISTORY_RELATIVE = f32(0.2)
HISTORY_COVERAGE = f32(0.6)


def reference_harmonic_order(base: int, candidate: int, *,
                             relative: float = 0.05,
                             allow_four_thirds: bool = False) -> float | None:
    """Compare bins as in 0x69c5c, using normal finite float32 arithmetic.

    The reference's output order can be written even on failure; this API
    exposes only accepted matches. The optional 4/3 branch overrides a
    successful integer match if its own residual is within tolerance.
    Restrict inputs to the nominal reference FFT and observed tolerances.
    """
    if any(type(v) is not int or not 0 <= v < 1024 for v in (base, candidate)):
        raise ValueError('expected reference spectrum bins')
    if relative not in (0.05, 0.1):
        raise ValueError('expected observed relative tolerance 0.05 or 0.1')
    if type(allow_four_thirds) is not bool:
        raise ValueError('expected a boolean option')
    if base == 0 or candidate == 0:
        return None
    a = f32(base * BIN_SCALE)
    b = f32(candidate * BIN_SCALE)
    # VFNMS: multiply then subtract the accumulator, without an intermediate
    # float32 rounding. For this bounded domain the product and difference
    # are exactly representable in binary64 before final float32 rounding.
    tolerance = max(2 * BIN_SCALE,
                    f32(f32(a + BIN_SCALE) * f32(f32(relative) + 1) - a))
    # 0xabdc8 rounds a positive float32 ratio to nearest, ties upward.
    order = math.floor(f32(b / a) + 0.5)
    accepted = None
    if order >= 2 and abs(f32(a - f32(b / order))) <= tolerance:
        accepted = float(order)
    if allow_four_thirds and abs(f32(a - f32(b / FOUR_THIRDS))) <= tolerance:
        accepted = FOUR_THIRDS
    return accepted


@dataclass(frozen=True)
class ReferenceHistory:
    positive_count: int
    median_nonzero: float
    near_count: int
    positive_fraction: float
    near_fraction: float
    newest_two_near: bool
    passes_history_gate: bool


def reference_history_gate(values: Sequence[float]) -> ReferenceHistory:
    """The 21-coordinate gate at 0x69ba4 and 0x6b28a..0x6b2fc.

    Accept only the finite nonnegative internal-coordinate domain. Index 0
    is newest because 0x6b242..0x6b26a shifts prior entries and prepends it.
    A passing gate is not the complete firmware spectral selector.
    """
    if len(values) != HISTORY_SIZE:
        raise ValueError('expected exactly 21 coordinates')
    if any(type(v) not in (int, float) or not math.isfinite(v) or not 0 <= v < 1024
           for v in values):
        raise ValueError('expected finite nonnegative spectrum coordinates')
    data = [f32(v) for v in values]
    positive = sorted(v for v in data if v > 0)
    n = len(positive)
    if n == 0:
        return ReferenceHistory(0, 0.0, 0, 0.0, 0.0, False, False)
    mid = n // 2
    median = positive[mid] if n % 2 else f32(f32(positive[mid - 1] + positive[mid]) * 0.5)
    tol = f32(median * HISTORY_RELATIVE)
    near = [abs(f32(v - median)) < tol for v in data]
    near_count = sum(near)
    pf = f32(n / HISTORY_SIZE)
    nf = f32(near_count / HISTORY_SIZE)
    latest = near[0] and near[1]
    return ReferenceHistory(n, median, near_count, pf, nf, latest,
                            pf > HISTORY_COVERAGE and nf > HISTORY_COVERAGE and latest)
