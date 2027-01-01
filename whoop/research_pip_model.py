"""Offline inspection of the pinned PIP reconstruction model, not a decoder."""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import struct
from dataclasses import dataclass
from pathlib import Path

REFERENCE_SHA256 = "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"
REFERENCE_SIZE = 1734960
STATIC_BASE = 0x49000  # Static reference import, not verified runtime mapping.


@dataclass(frozen=True)
class Layer:
    kind: str
    input_shape: tuple[int, ...]
    output_shape: tuple[int, ...]
    kernel: int
    stride: int
    bias_address: int
    weight_address: int
    scale_bits: int
    relu: bool

    @property
    def weights(self) -> int:
        return self.input_shape[0] * self.output_shape[0] * self.kernel

    @property
    def biases(self) -> int:
        return self.output_shape[0]


LAYERS = (
    Layer("conv1d", (1, 24), (8, 12), 6, 2, 0x1B19E4, 0x1B1A04, 0x3757FD10, True),
    Layer("conv1d", (8, 12), (16, 6), 6, 2, 0x1B1A64, 0x1B1AA4, 0x3840F993, True),
    Layer("dense", (96,), (8,), 1, 1, 0x1B2728, 0x1B2748, 0x3819C5ED, False),
    Layer("dense", (8,), (96,), 1, 1, 0x1B2D48, 0x1B2EC8, 0x3766EE2F, False),
    Layer("transpose_conv1d", (16, 6), (8, 12), 6, 2, 0x1B20A4, 0x1B20C4, 0x37A6D78A, True),
    Layer("transpose_conv1d", (8, 12), (1, 24), 6, 2, 0x1B26C4, 0x1B26C8, 0x373ABB0B, True),
)


def _tensor_regions(layer: Layer) -> tuple[tuple[int, int], tuple[int, int]]:
    bias = layer.bias_address - STATIC_BASE
    weight = layer.weight_address - STATIC_BASE
    return (bias, bias + 4 * layer.biases), (weight, weight + 2 * layer.weights)


def _inspect_tables(image: bytes) -> dict:
    """Private geometry helper; the public entry point checks the image hash."""
    layers = []
    regions = []
    for layer in LAYERS:
        bias, weight = _tensor_regions(layer)
        for start, end in (bias, weight):
            if not 0 <= start < end <= len(image):
                raise ValueError("truncated model tensor")
            regions.append((start, end))
        bias_data = image[bias[0]:bias[1]]
        weight_data = image[weight[0]:weight[1]]
        if not all(math.isfinite(x) for x in struct.unpack(f"<{layer.biases}f", bias_data)):
            raise ValueError("nonfinite bias")
        layers.append({
            "kind": layer.kind, "input_shape": list(layer.input_shape),
            "output_shape": list(layer.output_shape), "kernel": layer.kernel,
            "stride": layer.stride, "relu": layer.relu,
            "signed_int16_weights": layer.weights, "float32_biases": layer.biases,
            "weight_scale_bits": f"0x{layer.scale_bits:08x}",
            "weight_scale": struct.unpack("<f", struct.pack("<I", layer.scale_bits))[0],
            "weights_sha256": hashlib.sha256(weight_data).hexdigest(),
            "biases_sha256": hashlib.sha256(bias_data).hexdigest(),
        })
    regions.sort()
    if any(a[1] != b[0] for a, b in zip(regions, regions[1:])):
        raise ValueError("unexpected tensor gap or overlap")
    return {
        "reference_firmware": "50.41.1.0", "model_positions": 24,
        "comparison_positions": 25, "bottleneck_values": 8,
        "weights": sum(x.weights for x in LAYERS),
        "biases": sum(x.biases for x in LAYERS),
        "tensor_bytes": regions[-1][1] - regions[0][0],
        "layers": layers, "bit_exact_inference_verified": False,
        "capture_firmware_equivalence_verified": False,
    }


def inspect_reference_model(image: bytes) -> dict:
    """Inventory the original local image without exporting model coefficients."""
    if len(image) != REFERENCE_SIZE or hashlib.sha256(image).hexdigest() != REFERENCE_SHA256:
        raise ValueError("image is not the pinned expanded reference")
    return {**_inspect_tables(image), "image_sha256": REFERENCE_SHA256}


def reference_mse(normalized: list[float], reconstructed: list[float]) -> float:
    """Mathematical comparison only; no emulation or assessment-code prediction.

    The caller's 25th reconstruction slot stays zero. Do not substitute a
    waveform from R22/R26 for the unavailable internal normalized vector.
    """
    if len(normalized) != 25 or len(reconstructed) != 24:
        raise ValueError("expected 25 input and 24 reconstructed positions")
    if not all(math.isfinite(v) for v in (*normalized, *reconstructed)):
        raise ValueError("nonfinite model vector")
    result = math.fsum((a - b) ** 2 for a, b in zip(normalized, [*reconstructed, 0.0])) / 25
    if not math.isfinite(result):
        raise ValueError("nonfinite comparison")
    return result


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--image", type=Path, required=True)
    args = parser.parse_args()
    if args.image.stat().st_size != REFERENCE_SIZE:
        parser.error("expected the pinned expanded image size")
    print(json.dumps(inspect_reference_model(args.image.read_bytes()), indent=2))


if __name__ == "__main__":
    main()
