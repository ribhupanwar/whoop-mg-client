"""Pinned firmware pSNR arithmetic reference, never a production estimator.

Only the completely observed coefficient row is available. All arguments
are internal raw values, not V18 fields or calibrated physiological units.
This uses Python double precision, not instruction-exact binary32/FMA math.
"""
from __future__ import annotations

import math
import struct
from dataclasses import dataclass

FIRMWARE_SHA256 = "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"
# File 0x10b340..0x10b34f: complete row 1. The other rows have unread bytes.
ROW1_WORDS = (0x375A1A93, 0x38F59395, 0x3827C5AC, 0x3F800000)


def _float32(bits: int) -> float:
    return struct.unpack("<f", struct.pack("<I", bits))[0]


NOISE_CONSTANT = _float32(0x2AB46399)  # file 0x6982c
LOG_EPSILON = _float32(0x2EDBE6FF)  # file 0x5f9ec


@dataclass(frozen=True)
class PSNRMathEvidence:
    group_index: int
    noise_model_raw: float
    power_ratio_raw: float
    psnr_db_reference: float


def inspect_psnr_math(group_index: int, mean_raw: float, numerator_raw: float,
                      *, reference_image_sha256: str) -> PSNRMathEvidence | None:
    """Compare nonnegative internal inputs with the fully read reference row.

    Returning None is an evidence boundary, not a firmware validity flag.
    No quantized output, wire mapping, channel wavelength, or clinical
    interpretation is inferred. Capture provenance must be checked separately.
    """
    if reference_image_sha256 != FIRMWARE_SHA256 or type(group_index) is not int:
        return None
    if group_index != 1:
        return None
    if type(mean_raw) not in (float, int) or type(numerator_raw) not in (float, int):
        return None
    try:
        m, n = float(mean_raw), float(numerator_raw)
    except OverflowError:
        return None
    if not (math.isfinite(m) and math.isfinite(n) and m >= 0 and n >= 0):
        return None
    a, b, c, d = map(_float32, ROW1_WORDS)
    noise = (a * a * m * m + (NOISE_CONSTANT / b) * m + c * c) * d
    if not math.isfinite(noise) or noise <= 0:
        return None
    ratio = n / noise
    if not math.isfinite(ratio):
        return None
    db = 20.0 * math.log10(math.sqrt(ratio) + LOG_EPSILON)
    return PSNRMathEvidence(group_index, noise, ratio, db)
