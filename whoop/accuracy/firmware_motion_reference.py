"""Reference motion features, independent of the production activity detector.

The 50.41.1.0 reference routine repeats its last available acceleration
sample to fill 100 positions. Keep measured and repeated counts separate.
Only accept exact raw R21 words with the observed metadata; never round
through the generic Python decoded acceleration view first.
"""
from dataclasses import dataclass
import math
import struct


@dataclass(frozen=True)
class Statistics:
    minimum: float
    maximum: float
    range: float
    mean: float


@dataclass(frozen=True)
class FirmwareMotionReference:
    measured_samples: int
    repeated_positions: int
    axes: tuple[Statistics, ...]
    magnitude: Statistics
    max_adjacent_magnitude_delta: float


def _f32(x: float) -> float:
    return struct.unpack("<f", struct.pack("<f", x))[0]


def _statistics(values: list[float]) -> Statistics:
    total = values[0]
    for value in values[1:]:
        total = _f32(total + value)
    lo, hi = min(values), max(values)
    return Statistics(lo, hi, _f32(hi - lo), _f32(total / len(values)))


def compare_verified_inner(inner: bytes) -> FirmwareMotionReference | None:
    """Caller must supply CRC-verified inner bytes. Reference comparison only."""
    if len(inner) != 1232 or inner[0] not in (43, 47) or inner[1] != 21:
        return None
    rate, n = struct.unpack_from("<HH", inner, 14)
    if (not 2 <= n <= 100 or rate != 100 or inner[13] != 4
            or inner[18:20] != b"\x03\x00"
            or struct.unpack_from("<H", inner, 11)[0] >= 32768
            or struct.unpack_from("<H", inner, 622)[0] > 100):
        return None
    raw = [struct.unpack_from(f"<{n}h", inner, offset)
           for offset in (20, 220, 420)]
    if any(v in (-32768, 32767) for axis in raw for v in axis):
        return None
    axes = [[axis[min(i, n - 1)] / 4096.0 for i in range(100)]
            for axis in raw]
    # Float32-shaped arithmetic. Python double intermediates approximate
    # the two ARM fused multiply-adds; no bit-exact parity claim.
    norms = []
    for x, y, z in zip(*axes):
        xy = _f32(x * x + _f32(y * y))
        norms.append(_f32(math.sqrt(_f32(z * z + xy))))
    delta = max(_f32(abs(_f32(b - a))) for a, b in zip(norms, norms[1:]))
    return FirmwareMotionReference(n, 100 - n, tuple(map(_statistics, axes)),
                                   _statistics(norms), delta)
