"""Non-gating diagnostic decoder for R18 `inner[24]` bit 7 (direct-seed HR fallback).

Instruction-exact in authorized Maverick `50.41.1.0` firmware (`0x0abbf0` / `f:0x62bf0`,
single consumer `0x0acb3e..0x0acb5a`, peak-energy tracker `0x0b9b28`):
- `inner[24]` bit 7 (`0x80`) is set iff the 4-branch HR estimator selector enters
  `state == 3`: primary locked FFT bin (`[r5+0x1c98] == 0`), secondary cross-channel
  bin (`0x0ab9fc() == 0`), 3-channel consensus motion-harmonic bin from `0x0b4074`
  (`out+0xa4 -> [r5+0x1c9c] == 0`), and time-domain `60 / mean_IBI` float HR
  (`0x0ac438` -> `0x100abfd0 + 0xda0 = 0x100acd70` -> `out+0x00 > 0.0f`).
- In `state == 3`, `0x0b9b28` blends the spectral peak-energy tracker with
  `0.1 * new + 0.9 * prev`.

Binary equivalence with `50.44.1.0` is NOT assumed. Empirical evidence uses the
separate Type-40 `live_rr_record` stream (NOT clinical ECG). Never alters
production HR, HRV, RR, Sleep, Recovery, or Stress scoring.
"""
from __future__ import annotations

from dataclasses import dataclass

INNER24_BIT7_DIRECT_SEED_HR_FALLBACK = 0x80
INNER24_BIT6_REFERENCE_CARDIAC_FLAG = 0x40


@dataclass(frozen=True)
class Inner24HRSelectorDiagnostics:
    byte24_raw: int
    direct_seed_hr_fallback: bool
    reference_cardiac_bit6: bool


def decode_inner24_hr_selector_flags(byte24_raw: int | None) -> Inner24HRSelectorDiagnostics | None:
    """Decode non-gating `inner[24]` HR-selector diagnostic bits."""
    if byte24_raw is None or isinstance(byte24_raw, bool) or not isinstance(byte24_raw, int):
        return None
    if not 0 <= byte24_raw <= 255:
        return None
    return Inner24HRSelectorDiagnostics(
        byte24_raw=byte24_raw,
        direct_seed_hr_fallback=bool(byte24_raw & INNER24_BIT7_DIRECT_SEED_HR_FALLBACK),
        reference_cardiac_bit6=bool(byte24_raw & INNER24_BIT6_REFERENCE_CARDIAC_FLAG),
    )


def decode_inner24_from_auxiliary12(aux12: bytes | bytearray | memoryview | None) -> Inner24HRSelectorDiagnostics | None:
    """Decode `inner[24]` from the 12-byte `auxiliaryDiagnostics` slice (`aux12[0] == inner[24]`)."""
    if aux12 is None:
        return None
    data = bytes(aux12)
    if len(data) != 12:
        return None
    return decode_inner24_hr_selector_flags(data[0])
