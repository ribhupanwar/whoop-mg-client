"""Bounded offline comparison with the pinned 50.41.1.0 R18 writer.

The caller must supply CRC-verified historical inners from one capture
stream, retiring candidates at transport/session boundaries. A marker is
only a candidate start; no firmware identity or clinical signal is inferred.
No timestamps, reconstructed bytes or samples are included in the report.
"""
from __future__ import annotations

import struct
from collections import Counter
from dataclasses import dataclass, field

REFERENCE_FIRMWARE = "50.41.1.0"
REFERENCE_IMAGE_SHA256 = "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"
NIBBLE_COUNT = 460
BYTE_COUNT = 230


@dataclass(frozen=True)
class ReferenceSidebandBlock:
    """Opaque five-byte prefix and 75 signed-magnitude wire words.

    The reference writer differences 75 collected values (74 differences
    and a zero tail) and normalizes them. No calibrated units or anchor are
    established. Retain the sign bit, including negative zero, in raw_words.
    """
    prefix: bytes
    raw_words: tuple[int, ...]

    @property
    def reference_zero_tail(self) -> bool:
        return self.raw_words[-1] == 0

    @property
    def signed_magnitude_codes(self) -> tuple[int, ...]:
        return tuple(-(word & 0x7FFFFF) if word & 0x800000 else word
                     for word in self.raw_words)


def inspect_reference_block(data: bytes) -> ReferenceSidebandBlock | None:
    if len(data) != BYTE_COUNT:
        return None
    return ReferenceSidebandBlock(bytes(data[:5]), tuple(
        int.from_bytes(data[i:i + 3], "little") for i in range(5, BYTE_COUNT, 3)))


@dataclass
class ReferenceSidebandAudit:
    """One capture's observation counts, not a unique-record census.

    Only one candidate (230 bytes) is buffered. Failed candidates never
    discard or modify the source R18 frames. Interleaved non-R18 records
    do not extend a run; each accepted R18 header must advance exactly.
    """
    markers: int = 0
    completed: int = 0
    zero_tail_matches: int = 0
    nonzero_tail: int = 0
    longest_candidate_nibbles: int = 0
    interruptions: Counter[str] = field(default_factory=Counter)
    _last: tuple[int, int, int] | None = field(default=None, repr=False)
    _bytes: bytearray = field(default_factory=bytearray, repr=False)
    _count: int = field(default=0, repr=False)

    def _clear(self) -> None:
        self._last = None
        self._bytes.clear()
        self._count = 0

    def interrupt(self, reason: str) -> None:
        if self._count:
            self.interruptions[reason] += 1
        self._clear()

    def observe(self, inner: bytes) -> ReferenceSidebandBlock | None:
        if inner[:2] != b"\x2f\x12":
            return None
        if len(inner) != 112:
            self.interrupt("malformed_r18")
            return None
        index, unix, subsecond = struct.unpack_from("<IIH", inner, 3)
        marker = bool(inner[27] & 0x80)
        if marker:
            self.markers += 1
        if unix == 0 or subsecond >= 32768:
            self.interrupt("invalid_time")
            return None
        if self._count:
            assert self._last is not None
            previous_index, previous_unix, previous_subsecond = self._last
            if (index != (previous_index + 1) & 0xFFFFFFFF
                    or unix != previous_unix + 1 or subsecond != previous_subsecond):
                self.interrupt("identity_discontinuity")
            elif marker:
                self.interrupt("early_marker")
        if not self._count and not marker:
            return None
        nibble = inner[27] & 0x0F
        if self._count % 2 == 0:
            self._bytes.append(nibble)
        else:
            self._bytes[-1] |= nibble << 4
        self._count += 1
        self._last = index, unix, subsecond
        self.longest_candidate_nibbles = max(self.longest_candidate_nibbles, self._count)
        if self._count != NIBBLE_COUNT:
            return None
        block = inspect_reference_block(bytes(self._bytes))
        assert block is not None
        self.completed += 1
        if block.reference_zero_tail:
            self.zero_tail_matches += 1
        else:
            self.nonzero_tail += 1
        self._clear()
        return block

    def summary(self) -> dict:
        return {
            "reference_firmware": REFERENCE_FIRMWARE,
            "reference_image_sha256": REFERENCE_IMAGE_SHA256,
            "capture_firmware_equivalence_verified": False,
            "marker_observations": self.markers,
            "complete_230_byte_candidates": self.completed,
            "reference_zero_tail_matches": self.zero_tail_matches,
            "nonzero_tail_candidates": self.nonzero_tail,
            "longest_candidate_nibbles": self.longest_candidate_nibbles,
            "pending_candidate_nibbles": self._count,
            "interrupted_candidates_by_reason": dict(sorted(self.interruptions.items())),
        }
