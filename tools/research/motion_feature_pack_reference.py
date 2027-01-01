"""Research-only packing of already normalized motion vectors.

The two layouts are derived from the V28 static analysis of a motion row
builder, not from execution of the vendor models. This module does not
perform sensor fusion, resampling, calibration or inference.
"""
from math import hypot, isfinite


def _vector(values):
    vector = tuple(float(x) for x in values)
    if len(vector) != 3 or not all(isfinite(x) for x in vector):
        raise ValueError("expected three finite vector components")
    return vector


def pack_motion_row(user_acceleration, rotation_rate, gravity, width):
    """Pack named, already normalized vectors; never synthesize missing axes."""
    if width not in (9, 11):
        raise ValueError("unsupported research feature width")
    a, r, g = map(_vector, (user_acceleration, rotation_rate, gravity))
    magnitudes = (hypot(*a), hypot(*r))
    if width == 9:
        row = a + r + magnitudes + (sum(x*y for x, y in zip(a, g)),)
    else:
        row = a + r + g + magnitudes
    if not all(isfinite(x) for x in row):
        raise ValueError("nonfinite derived feature")
    return row
