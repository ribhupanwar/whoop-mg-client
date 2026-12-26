"""Passive R20 observational shape qualification, never a vital estimator.

The observed 2128-byte layout had a zero trailing byte in the retained
physical corpus. Other byte values remain raw diagnostic evidence, not a
proven corrupt record. Do not use the shadow status for BLE admission,
archive retention, pulse windows, respiratory estimates or scoring.
"""
from __future__ import annotations

from dataclasses import dataclass
from enum import Enum

from .records import V20DrainQuality, V20OpticalBuffer


class V20TailProvenance(str, Enum):
    OBSERVED_ZERO_TAIL = "observed_zero_tail"
    UNVERIFIED_NONZERO_TAIL = "unverified_nonzero_tail"


@dataclass(frozen=True)
class V20ShadowQuality:
    tail_provenance: V20TailProvenance
    structurally_clean_25hz: bool
    observed_tail_compatible_clean_25hz: bool
    clean_driven_blocks: int
    clean_driven_slots: int
    unique_clean_observational_signatures: int


def assess_v20_shadow(record: V20OpticalBuffer) -> V20ShadowQuality:
    """Describe one decoded frame only; no device or timing proof is inferred.

    Existing validated sample-count and quality rules are unchanged. An exact
    repeated observational signature does not prove physical duplication;
    differing signatures do not prove independent optical measurements either.
    No samples are discarded or exposed in the result.
    """
    quality = V20DrainQuality()
    quality.record(record)
    tail = (V20TailProvenance.OBSERVED_ZERO_TAIL if record.padding == 0
            else V20TailProvenance.UNVERIFIED_NONZERO_TAIL)
    blocks = slots = 0
    signatures = set()

    if record.sample_rate_hz == 25 and len(record.blocks) == 5:
        for block_index, block in enumerate(record.blocks):
            if block.is_dark_block:
                continue
            has_clean_slot = False
            for detector in (block.detector_a, block.detector_b):
                if (len(detector.samples) != 25
                        or any(x is None for x in detector.samples)
                        or detector.saturated_sample_count != 0
                        or detector.is_flatline):
                    continue
                has_clean_slot = True
                slots += 1
                # Both the route marker and block-local flags are literal
                # observations. Normalize disabled emitter source selectors:
                # they cannot distinguish illuminated measurements.
                signatures.add((
                    record.afe_peripheral, record.collection_configuration,
                    block.flags,
                    record.writer_fallback_route_raw if block_index == 3 else None,
                    block.source_a if block.drive_a else 0, block.drive_a,
                    block.source_b if block.drive_b else 0, block.drive_b,
                    detector.selector, detector.range, detector.offset,
                    detector.samples,
                ))
            blocks += int(has_clean_slot)

    # Same per-frame structural predicate as the existing native feature
    # provider. This is not the later inter-frame conflict/coverage or burst gate.
    structural = (
        slots > 0
        and quality.valid_sample_fraction is not None
        and quality.valid_sample_fraction >= 0.9
        and quality.saturated_samples == 0
        and quality.flatline_slots == 0
    )
    return V20ShadowQuality(
        tail, structural,
        structural and tail == V20TailProvenance.OBSERVED_ZERO_TAIL,
        blocks, slots, len(signatures),
    )
