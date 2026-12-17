"""Read-only evidence for the reference R18 spectral-source byte.

Pinned 50.41.1.0 writer rounds an internal spectral candidate and clamps
an unsigned word to 255. This does not establish the capture firmware,
physical frequency, cadence, heart rate, or validity of a measurement.
"""
from collections import Counter
from dataclasses import dataclass


@dataclass(frozen=True)
class SpectralSourceCode:
    raw: int

    @property
    def classification(self) -> str:
        if self.raw == 0:
            return "zero"
        if self.raw == 255:
            return "ceiling"
        return "interior"

    @property
    def reference_word_bounds(self) -> tuple[int, int]:
        """Bounds before the reference unsigned-byte clamp, not physical units."""
        return (self.raw, 0xFFFFFFFF if self.raw == 255 else self.raw)


def inspect_v18_spectral_source(inner: bytes) -> SpectralSourceCode | None:
    """Inspect an exact historical inner; caller must validate transport CRC."""
    if len(inner) != 112 or inner[:2] != b"\x2f\x12":
        return None
    return SpectralSourceCode(inner[97])


def count_v18_spectral_source(inner: bytes, counts: Counter) -> None:
    """Bounded per-code and endpoint-class occurrence/co-occurrence counts.

    Retain 255 as a potentially clamped code, not a proven sentinel or fault.
    Do not merge the pre-clamp word with other cardiac candidate fields.
    """
    code = inspect_v18_spectral_source(inner)
    if code is None:
        return
    counts["b97_reference_occurrences"] += 1
    psnr = inner[100:102]
    declared = inner[15]
    positive_rr = 1 <= declared <= 4 and any(
        int.from_bytes(inner[16 + i * 2:18 + i * 2], "little") > 0
        for i in range(declared)
    )
    for group in (f"b97_reference_{code.classification}", f"b97_code_{code.raw}"):
        counts[group + "_trials"] += 1
        counts[group + "_both_psnr_80"] += int(psnr == b"\x80\x80")
        counts[group + "_neither_psnr_80"] += int(128 not in psnr)
        counts[group + "_b74_in_70_100"] += int(70 <= inner[74] <= 100)
        counts[group + "_positive_declared_rr"] += int(positive_rr)
