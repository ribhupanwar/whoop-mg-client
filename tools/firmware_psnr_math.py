"""Pinned firmware pSNR arithmetic reference, never a production estimator.

All six coefficient rows are verified against the pinned image. Arguments
are internal raw values, not V18 fields or calibrated physiological units.
This uses Python double precision, not instruction-exact binary32/FMA math.
"""
from __future__ import annotations

import math
import struct
from dataclasses import dataclass

FIRMWARE_SHA256 = "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"
# File 0x10b330..0x10b38f, verified by the hash-pinned raw image probe.
ROW0_WORDS = (0x37D1B717, 0x3875C945, 0x38BCBE62, 0x3F800000)
ROW1_WORDS = (0x375A1A93, 0x38F59395, 0x3827C5AC, 0x3F800000)
COEFFICIENT_WORDS = (ROW0_WORDS, ROW1_WORDS, ROW0_WORDS, ROW0_WORDS, ROW0_WORDS, ROW0_WORDS)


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
    """Compare nonnegative internal inputs with the fully read reference table.

    Returning None is an evidence boundary, not a firmware validity flag.
    No quantized output, wire mapping, channel wavelength, or clinical
    interpretation is inferred. Capture provenance must be checked separately.
    """
    if reference_image_sha256 != FIRMWARE_SHA256 or type(group_index) is not int:
        return None
    if not 0 <= group_index < len(COEFFICIENT_WORDS):
        return None
    if type(mean_raw) not in (float, int) or type(numerator_raw) not in (float, int):
        return None
    try:
        m, n = float(mean_raw), float(numerator_raw)
    except OverflowError:
        return None
    if not (math.isfinite(m) and math.isfinite(n) and m >= 0 and n >= 0):
        return None
    a, b, c, d = map(_float32, COEFFICIENT_WORDS[group_index])
    noise = (a * a * m * m + (NOISE_CONSTANT / b) * m + c * c) * d
    if not math.isfinite(noise) or noise <= 0:
        return None
    ratio = n / noise
    if not math.isfinite(ratio):
        return None
    db = 20.0 * math.log10(math.sqrt(ratio) + LOG_EPSILON)
    return PSNRMathEvidence(group_index, noise, ratio, db)
