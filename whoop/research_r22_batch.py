"""Read-only, pinned-image R22 caller census plus local PIP synthetic probes."""
from __future__ import annotations

import argparse
import json
import struct
from pathlib import Path

from .research_pip_startup import (
    REFERENCE_SHA256, REFERENCE_SIZE, _branch_target, inspect_reference_startup,
)

# File offsets and argument registers, not verified runtime call addresses.
# The typed storage reader receives a pointer, not a descriptor ID.
RESOLVERS = ((0x68580, 0), (0x4EDFC, 0), (0x7AAB0, 1),
             (0x7AAFC, None), (0x6870E, None))
LIMIT = 128


def _adjacent_id(half: tuple[int, ...], i: int, reg: int | None) -> list[dict]:
    """Encoding-only adjacent immediate candidates; never prove argument flow."""
    if reg is None or i == 0:
        return []
    result = []
    prior = half[i - 1]
    if prior & 0xF800 == 0x2000 and (prior >> 8) & 7 == reg:
        result.append({"instruction_offset": hex((i - 1) * 2),
                       "form": "movs_imm8", "candidate_id": prior & 255})
    if i >= 2:
        first, second = half[i - 2], prior
        if first & 0xFBF0 == 0xF240 and not second & 0x8000 and (second >> 8) & 15 == reg:
            value = ((first & 15) << 12) | (((first >> 10) & 1) << 11)
            value |= ((second >> 12) & 7) << 8 | (second & 255)
            result.append({"instruction_offset": hex((i - 2) * 2),
                           "form": "movw_imm16", "candidate_id": value})
    return result


def _resolver_census(image: bytes) -> dict:
    """Scan all halfwords for direct branch encodings to selected functions."""
    half = struct.unpack_from(f"<{len(image) // 2}H", image)
    targets = dict(RESOLVERS)
    counts = dict.fromkeys(targets, 0)
    id7_counts = dict.fromkeys(targets, 0)
    rows = {target: [] for target in targets}
    for i, first in enumerate(half):
        off = 2 * i
        branch = _branch_target(first, half[i + 1], off) if i + 1 < len(half) else None
        if first & 0xF800 == 0xE000:
            delta = (first & 0x7FF) << 1
            if delta & 0x800:
                delta -= 0x1000
            branch = ("b.n", off + 4 + delta)
        if branch is None or branch[1] not in targets:
            continue
        kind, target = branch
        counts[target] += 1
        candidates = _adjacent_id(half, i, targets[target])
        id7_counts[target] += int(any(row["candidate_id"] == 7 for row in candidates))
        if len(rows[target]) < LIMIT:
            rows[target].append({"file_offset": hex(off), "kind": kind,
                                 "adjacent_id_candidates": candidates})
    return {"targets": [{"target_file_offset": hex(target), "argument_register": reg,
                         "direct_encoding_count": counts[target],
                         "adjacent_id7_candidate_count": id7_counts[target] if reg is not None else None,
                         "truncated": counts[target] > LIMIT, "matches": rows[target]}
                        for target, reg in RESOLVERS],
            "instruction_boundaries_verified": False, "argument_flow_verified": False,
            "indirect_call_coverage_verified": False, "v8_consumer_verified": False}


def _model_probes(image: bytes) -> dict:
    from .research_pip_inference import run_reference_probes
    return run_reference_probes(image)


def run_reference_batch(image: bytes) -> dict:
    """Validate the image before candidate scan or numerical probes."""
    startup = inspect_reference_startup(image, trace_candidates=True)
    census = _resolver_census(image)
    try:
        numerical = {"status": "completed", "report": _model_probes(image)}
    except (ValueError, OverflowError, IndexError, struct.error) as exc:
        # Keep independently successful startup/census evidence if the
        # numerical candidate fails; never substitute fabricated results.
        numerical = {"status": "probe_failed", "error_type": type(exc).__name__}
    return {"image_sha256": REFERENCE_SHA256, "reference_firmware": "50.41.1.0",
            "startup_and_existing_candidates": startup, "resolver_census": census,
            "pip_synthetic_probes": numerical, "physical_firmware_execution_verified": False,
            "bit_exact_inference_verified": False, "effective_emission_verified": False}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--image", type=Path, required=True)
    args = parser.parse_args()
    if args.image.stat().st_size != REFERENCE_SIZE:
        parser.error("expected the pinned expanded image size")
    print(json.dumps(run_reference_batch(args.image.read_bytes()), indent=2, allow_nan=False))


if __name__ == "__main__":
    main()
