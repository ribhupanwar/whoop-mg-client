"""Independent arithmetic reference for 50.41 motion descriptors.

Explicit prior state and processed input only. No recovered model weights,
R21 calibration, physical activity classifier, or production scoring.
"""
from dataclasses import dataclass
import math
import struct


def f32(x: float) -> float:
    return struct.unpack('<f', struct.pack('<f', x))[0]


# Double intermediates approximate ARM single-precision fused operations.
def madd(acc: float, a: float, b: float) -> float:
    return f32(acc + a * b)


def dot(a: list[float], b: list[float]) -> float:
    acc = 0.0
    for x, y in zip(a, b):
        acc = madd(acc, x, y)
    return acc


@dataclass(frozen=True)
class PredictionUpdate:
    coefficients: tuple[float, ...]
    history: tuple[float, ...]
    residual_energy: float
    iterations: int


def update(history: list[float], coefficients: list[float], samples: list[float]) -> PredictionUpdate | None:
    """Bounded reference of 0x68124 and 0x67f98, zero regularization.

    15 preceding averaged samples, 15 coefficients, 25 current averaged
    samples. Residual energy is measured BEFORE updating coefficients.
    Reject nonfinite/overflow inputs rather than emulate unsafe FP states.
    """
    if len(history) != 15 or len(coefficients) != 15 or len(samples) != 25:
        return None
    try:
        h, c, y = ([f32(v) for v in values] for values in (history, coefficients, samples))
        if not all(math.isfinite(v) for v in h + c + y):
            return None
        x = h + y
        rows = [x[i:i + 15] for i in range(25)]
        cols = [x[i:i + 25] for i in range(15)]
        errors = [f32(v - dot(row, c)) for v, row in zip(y, rows)]
        energy = dot(errors, errors)
        residual = [dot(col, errors) for col in cols]
        direction = residual.copy()
        delta = [0.0] * 15
        norm = dot(residual, residual)
        epsilon = f32(1e-10)
        iterations = 0
        for _ in range(5):
            projected = [dot(row, direction) for row in rows]
            normal = [dot(col, projected) for col in cols]
            denominator = dot(direction, normal)
            if not math.isfinite(denominator) or denominator < 0:
                return None
            if denominator < epsilon:
                break
            alpha = f32(norm / denominator)
            delta = [madd(d, alpha, p) for d, p in zip(delta, direction)]
            residual = [madd(r, -alpha, n) for r, n in zip(residual, normal)]
            next_norm = dot(residual, residual)
            iterations += 1
            if next_norm < epsilon:
                break
            beta = f32(next_norm / norm)
            direction = [f32(f32(beta * p) + r) for p, r in zip(direction, residual)]
            norm = next_norm
        result = tuple(f32(a + b) for a, b in zip(c, delta))
        if not all(math.isfinite(v) for v in (*result, energy)):
            return None
        return PredictionUpdate(result, tuple(x[25:40]), energy, iterations)
    except (OverflowError, ZeroDivisionError, ValueError):
        return None


def feature_vector(axes: list[PredictionUpdate], axis_energy: list[float]) -> tuple[float, ...] | None:
    """51-slot layout, not a model prediction. Axis energies supplied explicitly."""
    if len(axes) != 3 or len(axis_energy) != 3 or any(len(a.coefficients) != 15 for a in axes):
        return None
    if any(not math.isfinite(v) or v < 0 for v in axis_energy + [a.residual_energy for a in axes]):
        return None
    values = tuple(v for a in axes for v in a.coefficients) + tuple(axis_energy) + tuple(a.residual_energy for a in axes)
    return values if all(math.isfinite(v) for v in values) else None
