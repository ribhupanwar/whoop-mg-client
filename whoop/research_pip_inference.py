"""Offline instruction-derived PIP numerical candidate; never a scoring gate."""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import struct
from pathlib import Path

from .research_pip_model import LAYERS, REFERENCE_SIZE, inspect_reference_model, _tensor_regions, reference_mse


def encoder_schedule(width: int, outputs: int) -> tuple[tuple[int, int], ...]:
    """Input start/count for writes to output positions 1..length-1."""
    if (width, outputs) not in ((24, 8), (12, 16)):
        raise ValueError("unsupported encoder geometry")
    terms = []
    for t in range(width // 2 - 1):
        start = 2 * t
        bound = outputs if start + 6 <= width else outputs - 2 * (6 - width) - 4 * t
        if bound == width:
            bound = 4
        count = min(6, bound)
        if count < 0 or start + count > width:
            raise ValueError("encoder dot outside input channel")
        terms.append((start, count))
    return tuple(terms)


def decoder_schedule(width: int, t: int) -> tuple[tuple[int, int], ...]:
    """0x7cfd0/0x7cdb4 stride/reversal, for the inspected even widths."""
    if width not in (6, 12) or not 0 <= t < 2 * width:
        raise ValueError("unsupported decoder position")
    # Equivalent index pairs for these exact call geometries (stride 2,
    # kernel 6). Each pair is input position and signed-weight position.
    return tuple((i, t + 2 - 2 * i) for i in range(width) if 0 <= t + 2 - 2 * i < 6)


def _f32(x: float) -> float:
    value = struct.unpack("<f", struct.pack("<f", x))[0]
    if not math.isfinite(value):
        raise ValueError("nonfinite arithmetic")
    return value


def _muladd(a: float, b: float, c: float) -> float:
    # Double evaluation then binary32 rounding is a numerical candidate,
    # not proof of exact Cortex-M FMA or floating-point control state.
    return _f32(a * b + c)


def _scale(layer) -> float:
    return struct.unpack("<f", struct.pack("<I", layer.scale_bits))[0]


def _encoder(layer, biases, weights, storage, input_base, output_base):
    ci, width = layer.input_shape
    co, length = layer.output_shape
    if not 0 <= output_base <= len(storage) - co * length:
        raise ValueError("encoder output outside modeled buffers")
    for o in range(co):
        for t, (start, count) in enumerate(encoder_schedule(width, co), start=1):
            value = biases[o]
            for i in range(ci):
                dot = 0.0
                for k in range(count):
                    index = input_base + i * width + start + k
                    if not 0 <= index < len(storage):
                        raise ValueError("encoder read outside modeled buffers")
                    dot = _muladd(weights[(o * ci + i) * 6 + k], storage[index], dot)
                value = _muladd(dot, _scale(layer), value)
            storage[output_base + o * length + t] = value
    # Rectification follows the complete call, not each intermediate dot.
    for j in range(output_base, output_base + co * length):
        storage[j] = max(0.0, storage[j])


def _dense(layer, biases, weights, values):
    ci, co = layer.input_shape[0], layer.output_shape[0]
    out = []
    for o in range(co):
        dot = 0.0
        for i in range(ci):
            dot = _muladd(weights[o * ci + i], values[i], dot)
        out.append(_muladd(dot, _scale(layer), biases[o]))
    return out


def _decoder(layer, biases, weights, values):
    ci, width = layer.input_shape
    co, length = layer.output_shape
    out = []
    for o in range(co):
        for t in range(length):
            value = biases[o]
            for i in range(ci):
                dot = 0.0
                for j, k in decoder_schedule(width, t):
                    dot = _muladd(weights[(i * co + o) * 6 + k], values[i * width + j], dot)
                value = _muladd(dot, _scale(layer), value)
            out.append(max(0.0, value))
    return out


def _infer_with_scratch(normalized, tensors, scratch_seed=None):
    """Return output and modeled post-call scratch A/B, not measured RAM."""
    if len(normalized) != 25 or not all(math.isfinite(v) for v in normalized):
        raise ValueError("expected 25 finite normalized values")
    # The encoder starts each channel at destination index 1 (0x7cf0e)
    # and stops at the exclusive channel end (0x7cf18/0x7cf80).
    # Index 0 is retained, then rectified with the rest of the buffer.
    # Initial scratch contents on the physical device are not established.
    if scratch_seed is None:
        scratch_seed = ([0.0] * 96, [0.0] * 96)
    if len(scratch_seed) != 2 or any(len(x) != 96 for x in scratch_seed):
        raise ValueError("expected two 96-value scratch buffers")
    storage = [_f32(x) for x in normalized[:24]] + [
        _f32(x) for values in scratch_seed for x in values]
    b, w = tensors[0]
    _encoder(LAYERS[0], b, w, storage, 0, 24)
    b, w = tensors[1]
    _encoder(LAYERS[1], b, w, storage, 24, 120)
    encoded = storage[120:216]
    values = [encoded[c * 6 + t] for t in range(6) for c in range(16)]
    for layer, (b, w) in zip(LAYERS[2:4], tensors[2:4]):
        values = _dense(layer, b, w, values)
    values = [values[t * 16 + c] for c in range(16) for t in range(6)]
    # 0x7d1f2: transpose dense-2 output from A into B.
    scratch_b = values
    b, w = tensors[4]
    # 0x7d218/220: decoder-1 output and rectification overwrite A.
    scratch_a = _decoder(LAYERS[4], b, w, scratch_b)
    b, w = tensors[5]
    # 0x7d24c/25a: decoder-2 writes caller output, not A or B.
    result = _decoder(LAYERS[5], b, w, scratch_a)
    return result, (scratch_a, scratch_b)


def _infer(normalized, tensors, scratch_seed=None):
    return _infer_with_scratch(normalized, tensors, scratch_seed)[0]


def _sequence_probes(tensors):
    """Compare uninterrupted candidate calls to per-call zeroed scratch.

    This is one hypothetical lifecycle: no reset, other writer or interrupted
    call between invocations. Do not interpret it as measured band behavior.
    """
    vectors = {"zero": [0.0] * 25, "impulse": [1.0] + [0.0] * 24,
               "ramp": [i / 24 for i in range(25)]}
    reports = {}
    for name, order in (("repeated_zero", ("zero",) * 4),
                        ("mixed", ("zero", "impulse", "ramp", "zero"))):
        state = None
        rows = []
        for label in order:
            values = vectors[label]
            result, state = _infer_with_scratch(values, tensors, state)
            baseline = _infer(values, tensors)
            digest = hashlib.sha256(struct.pack("<24f", *result)).hexdigest()
            baseline_digest = hashlib.sha256(struct.pack("<24f", *baseline)).hexdigest()
            rows.append({"input": label, "output_sha256": digest,
                         "zero_reset_output_sha256": baseline_digest,
                         "differs_from_per_call_zero": digest != baseline_digest,
                         "mathematical_mse": reference_mse(values, result),
                         "post_call_scratch_sha256": [hashlib.sha256(struct.pack("<96f", *buf)).hexdigest()
                                                     for buf in state]})
        reports[name] = rows
    return {"sequences": reports, "assumed_no_intervening_writes": True,
            "initial_state": "zero_initialized_synthetic",
            "physical_scratch_lifecycle_verified": False,
            "bit_exact_inference_verified": False}


def run_reference_probes(image: bytes) -> dict:
    """Read the pinned local image and run only deterministic synthetic probes."""
    inventory = inspect_reference_model(image)
    tensors = []
    for layer in LAYERS:
        bias, weight = _tensor_regions(layer)
        tensors.append((struct.unpack(f"<{layer.biases}f", image[bias[0]:bias[1]]),
                        struct.unpack(f"<{layer.weights}h", image[weight[0]:weight[1]])))
    probes = {}
    for name, values in (("zero", [0.0] * 25), ("impulse", [1.0] + [0.0] * 24),
                         ("ramp", [i / 24 for i in range(25)])):
        result = _infer(values, tensors)
        probes[name] = {"output_sha256": hashlib.sha256(struct.pack("<24f", *result)).hexdigest(),
                        "mathematical_mse": reference_mse(values, result)}
    # Separate deterministic initial-state sensitivity check. It is not
    # a prediction of retained physical RAM or a second captured waveform.
    seeded = ([0.25] * 96, [0.5] * 96)
    sensitivity = {}
    for name, values in (("zero", [0.0] * 25), ("impulse", [1.0] + [0.0] * 24),
                         ("ramp", [i / 24 for i in range(25)])):
        result = _infer(values, tensors, seeded)
        digest = hashlib.sha256(struct.pack("<24f", *result)).hexdigest()
        sensitivity[name] = {"output_sha256": digest,
                             "differs_from_zero_initialized": digest != probes[name]["output_sha256"],
                             "mathematical_mse": reference_mse(values, result)}
    return {"inventory": inventory, "probes": probes,
            "probe_initial_scratch": "zero_initialized_synthetic",
            "seeded_scratch_sensitivity": sensitivity,
            "consecutive_call_candidate": _sequence_probes(tensors),
            "encoder_boundary_schedule": [encoder_schedule(24, 8), encoder_schedule(12, 16)],
            "encoder_first_position_retained": True,
            "encoder_dot_crosses_input_channel": False,
            "physical_initial_scratch_verified": False,
            "bit_exact_inference_verified": False,
            "physical_assessment_code_verified": False}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--image", type=Path, required=True)
    args = parser.parse_args()
    if args.image.stat().st_size != REFERENCE_SIZE:
        parser.error("expected the pinned expanded image size")
    print(json.dumps(run_reference_probes(args.image.read_bytes()), indent=2))


if __name__ == "__main__":
    main()
