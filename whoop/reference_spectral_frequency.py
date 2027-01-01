"""Pinned-reference spectral grid and raw gait comparison; not a metric decoder."""
from collections import Counter
from fractions import Fraction
import struct

REAL_FFT_POINTS = 2048
COMPLEX_FFT_POINTS = 1024
REFERENCE_RATE_HZ = 25  # nominal 100 Hz acquisition, decimated by four
WINDOW_POSITIONS = 250
BIN_HZ = Fraction(REFERENCE_RATE_HZ, REAL_FFT_POINTS)
BIN_CYCLES_PER_MINUTE = BIN_HZ * 60


def reference_coordinate_bounds(raw: int) -> tuple[Fraction, Fraction | None] | None:
    """Nominal grid coordinates, not an observed frequency or step rate.

    Zero is unqualified; 255 is a clamped lower coordinate only. Interior
    codes identify rounded internal bins, not the original unrounded value.
    """
    if type(raw) is not int or not 0 <= raw <= 255:
        raise ValueError("expected an unsigned byte")
    if raw == 0:
        return None
    lower = raw * BIN_HZ
    return lower, None if raw == 255 else lower


def _f32(value: float) -> float:
    return struct.unpack("<f", struct.pack("<f", value))[0]


_PAIR_RELATIVE = struct.unpack("<f", bytes.fromhex("0100613d"))[0]


def reference_axis_pair_mean(first: int, second: int) -> float | None:
    """Reference 0x69ab0 positive-bin agreement; not the full selector.

    Reproduce its ordered, strict comparison with float32 intermediates.
    A zero return from firmware means no agreeing positive pair here.
    The first argument controls tolerance, so do not reorder inputs.
    """
    if any(type(x) is not int or not 0 <= x < COMPLEX_FFT_POINTS
           for x in (first, second)):
        raise ValueError("expected a reference spectrum bin")
    if first == 0 or second == 0:
        return None
    tolerance = min(6.0, max(3.0, _f32(first * _PAIR_RELATIVE)))
    difference = _f32(abs(first - second) * float(BIN_CYCLES_PER_MINUTE))
    return (first + second) * 0.5 if difference < tolerance else None


def count_reference_spectral_gait(inner: bytes, counts: Counter) -> None:
    """Cross-count raw fields only; no conversion or implied gait validity."""
    if len(inner) != 112 or inner[:2] != b"\x2f\x12":
        return
    code = inner[97]
    gait = inner[55]
    cadence_word = int.from_bytes(inner[51:53], "little")
    spectral = "zero" if code == 0 else "ceiling" if code == 255 else "interior"
    gait_group = str(gait) if gait in (0, 1, 2, 255) else "other"
    cadence = ("zero" if cadence_word == 0 else "ff" if cadence_word == 255
               else "byte" if cadence_word < 255 else "wide")
    counts["reference_spectral_gait_occurrences"] += 1
    counts[f"reference_spectral_{spectral}_gait_{gait_group}"] += 1
    counts[f"reference_spectral_{spectral}_gait_{gait_group}_cadence_{cadence}"] += 1


def reference_grid_metadata() -> dict:
    """Serializable, explicitly conditional reference-grid provenance."""
    return {
        "reference_firmware": "50.41.1.0",
        "reference_real_fft_points": REAL_FFT_POINTS,
        "reference_complex_fft_points": COMPLEX_FFT_POINTS,
        "input_window_positions": WINDOW_POSITIONS,
        "nominal_decimated_sample_rate_hz": REFERENCE_RATE_HZ,
        "nominal_bin_hz_numerator": BIN_HZ.numerator,
        "nominal_bin_hz_denominator": BIN_HZ.denominator,
        "reference_bin_cycles_per_minute": float(BIN_CYCLES_PER_MINUTE),
        "comparison_only": True,
        "capture_provenance_verified": False,
        "physical_frequency_verified": False,
        "cadence_or_heart_rate_verified": False,
    }
