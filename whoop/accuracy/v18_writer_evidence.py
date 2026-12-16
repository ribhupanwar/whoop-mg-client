"""Read-only comparisons to the pinned Maverick 50.41.1.0 R18 writer.

No record provenance, physiological units, validity or firmware compatibility
is inferred from a match. A disagreement is evidence, not a rejection reason.
"""
from __future__ import annotations

from collections import Counter
from dataclasses import dataclass

from .v18_optical_log_evidence import optical_log_kind

SOURCE_IMAGE_SHA256 = "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"
ZERO_REGIONS = ((13, 14), (52, 53), (57, 61), (75, 96), (102, 105), (109, 112))
_ZERO_PATTERNS = tuple((lo, hi, bytes(hi - lo)) for lo, hi in ZERO_REGIONS)


def _signed_byte(value: int) -> int:
    return value - 256 if value >= 128 else value


@dataclass(frozen=True)
class V18WriterFields:
    capped_unsigned_raw: int
    unsigned_pair_raw: tuple[int, int]
    signed_pair_raw: tuple[int, int]
    signed_pair_bits: tuple[int, int]
    status_words_raw: tuple[int, int, int]
    state_groups_raw: tuple[int, int, int, int]
    marker96_raw: int
    zero_region_mismatches: tuple[tuple[int, int], ...]


def inspect_writer_fields(inner: bytes) -> V18WriterFields | None:
    """Inspect an exact R18 inner record; caller must establish wire integrity."""
    if len(inner) != 112 or inner[:2] != b"\x2f\x12":
        return None
    a, b = inner[100], inner[101]
    return V18WriterFields(
        inner[97], (inner[98], inner[99]), (_signed_byte(a), _signed_byte(b)), (a, b),
        tuple(int.from_bytes(inner[i:i + 2], "little") for i in (67, 69, 71)),
        tuple((inner[73] >> shift) & 3 for shift in (0, 2, 4, 6)),
        inner[96],
        tuple((lo, hi) for lo, hi, zero in _ZERO_PATTERNS if inner[lo:hi] != zero),
    )


def accumulate_writer_evidence(inner: bytes, counts: Counter) -> None:
    """Add bounded aggregate counts to a wire-verified archive audit.

    Counts compare all firmware cohorts against the same static reference.
    No mismatching record is removed or downgraded.
    """
    if len(inner) != 112 or inner[:2] != b"\x2f\x12":
        return
    prefix = "fw5041_r18_"
    counts[prefix + "trials"] += 1
    mismatch = False
    for lo, hi, zero in _ZERO_PATTERNS:
        if inner[lo:hi] != zero:
            mismatch = True
            counts[f"{prefix}nonzero_region_{lo}_{hi - 1}"] += 1
    counts[prefix + "zero_shape_mismatch" if mismatch else prefix + "zero_shape_match"] += 1
    value = inner[97]
    counts[prefix + "byte97_" + ("zero" if value == 0 else "ceiling" if value == 255 else "interior")] += 1
    a, b = inner[100] == 0x80, inner[101] == 0x80
    counts[prefix + "signed_pair_80_" + ("both" if a and b else "one" if a or b else "neither")] += 1
    # Preserve the 0xff quantizer endpoint independently for each unsigned byte.
    counts[prefix + "byte98_ff"] += int(inner[98] == 255)
    counts[prefix + "byte99_ff"] += int(inner[99] == 255)
    # The first status word can be set after bit 6 is copied into the
    # second word. Equality is not required by the pinned writer.
    first, second = bool(inner[24] & 0x40), bool(inner[28] & 0x40)
    relation = ("both_set" if second else "first_only") if first else (
        "second_only" if second else "both_clear")
    counts[prefix + "cardiac_bit6_trials"] += 1
    counts[prefix + "cardiac_bit6_" + relation] += 1
    counts[prefix + "cardiac_bit6_reference_compatible"] += int(relation != "second_only")
    for offset in (100, 101):
        kind = optical_log_kind(_signed_byte(inner[offset]))
        counts[f"{prefix}signed{offset}_log_{kind}"] += 1
