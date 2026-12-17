"""Read-only 50.41.1.0 acceleration source comparison for R21 wire records.

The pinned reference writer expands three signed axes to a 100-position
processing window. A short nonzero count holds its final value internally.
This projection is NOT a new sensor observation, a live firmware identity
check, or a replacement for the production R21 decoder.
"""
from collections import Counter
from dataclasses import dataclass
import struct

REFERENCE_ACCEL_SCALE = 1.0 / 4096.0
WINDOW_POSITIONS = 100


def _counts(inner: bytes) -> tuple[int, int] | None:
    if len(inner) != 1232 or inner[0] not in (0x2F, 0x2B) or inner[1] != 21:
        return None
    return struct.unpack_from("<H", inner, 16)[0], struct.unpack_from("<H", inner, 622)[0]


@dataclass(frozen=True)
class ReferenceMotionSource:
    raw_axes: tuple[tuple[int, ...], ...]

    @property
    def declared_positions(self) -> int:
        return len(self.raw_axes[0])

    @property
    def reference_hold_positions(self) -> int:
        return WINDOW_POSITIONS - self.declared_positions

    @property
    def reference_processing_axes(self) -> tuple[tuple[float, ...], ...]:
        """Comparison-only internal projection; never persist the held tail."""
        return tuple(tuple(v * REFERENCE_ACCEL_SCALE for v in axis)
                     + (axis[-1] * REFERENCE_ACCEL_SCALE,) * self.reference_hold_positions
                     for axis in self.raw_axes)

    @property
    def reference_tag6_raw_axes(self) -> tuple[tuple[int, ...], ...] | None:
        """Every fourth raw value, only with all 100 positions declared.

        No claim that a same-epoch R22 specimen was produced or that short
        blocks have zero/stale padding. Axis order is the wire array order.
        """
        if self.declared_positions != WINDOW_POSITIONS:
            return None
        return tuple(axis[::4] for axis in self.raw_axes)


def inspect_reference_motion_source(inner: bytes) -> ReferenceMotionSource | None:
    """Read declared raw samples; caller must independently verify wire CRC."""
    counts = _counts(inner)
    if counts is None:
        return None
    accel, gyro = counts
    if not 1 <= accel <= WINDOW_POSITIONS or gyro > WINDOW_POSITIONS:
        return None
    axes = tuple(struct.unpack_from(f"<{accel}h", inner, 20 + axis * 200)
                 for axis in range(3))
    return ReferenceMotionSource(axes)


def count_reference_motion_source(inner: bytes, counts: Counter) -> None:
    """Bounded raw occurrence census, keeping live/history distinct."""
    declared = _counts(inner)
    if declared is None:
        return
    accel, gyro = declared
    route = "history" if inner[0] == 0x2F else "live"
    key = f"r21_reference_motion_{route}_"
    counts[key + "occurrences"] += 1
    if accel > WINDOW_POSITIONS or gyro > WINDOW_POSITIONS:
        counts[key + "malformed_counts"] += 1
    elif accel == 0:
        counts[key + "zero_accel"] += 1
    else:
        counts[key + ("full_accel" if accel == WINDOW_POSITIONS else "short_accel")] += 1
        counts[key + "declared_positions"] += accel
        counts[key + "reference_hold_positions"] += WINDOW_POSITIONS - accel
