"""Offline evidence for the reference event-0x3d diagnostic summary.

The three bytes are not R22 master/version readbacks. The caller must supply
CRC-validated inner frames. Neither a shape match nor a bit match establishes
installed-firmware identity or actual sensor emission.
"""
from collections import Counter

EVENT_NUMBER = 0x3D
EVENT_TYPES = (0x30, 0x32, 0x36)
REFERENCE_INNER_BYTES = 52
REFERENCE_PAYLOAD_BYTES = 40
REFERENCE_PAYLOAD_REVISION = 2
TRIPLET_OFFSET = 45
REFERENCE_MASK_BITS = (0, 1, 2, 3, 5, 6, 7)


def count_reference_config_summary(inner: bytes, counts: Counter) -> None:
    """Count candidates, shape differences and bounded triplet observations."""
    if len(inner) < 4 or inner[0] not in EVENT_TYPES:
        return
    if int.from_bytes(inner[2:4], 'little') != EVENT_NUMBER:
        return
    counts['reference_config_summary_event_occurrences'] += 1
    if (inner[0] != 0x30 or len(inner) != REFERENCE_INNER_BYTES
            or int.from_bytes(inner[10:12], 'little') != REFERENCE_PAYLOAD_BYTES
            or inner[12] != REFERENCE_PAYLOAD_REVISION):
        counts['reference_config_summary_different_shape'] += 1
        return
    counts['reference_config_summary_matching_shape'] += 1
    first, second, mask = inner[TRIPLET_OFFSET:TRIPLET_OFFSET + 3]
    if (first, second) not in ((11, 1), (12, 0)) or mask & 0x10:
        counts['reference_config_summary_different_triplet'] += 1
        return
    counts['reference_config_summary_matching_triplet'] += 1
    counts[f'reference_config_summary_pair_{first}_{second}'] += 1
    for bit in REFERENCE_MASK_BITS:
        if mask & (1 << bit):
            counts[f'reference_config_summary_mask_bit{bit}_set'] += 1


def reference_config_summary_metadata() -> dict:
    return {
        'comparison_only': True,
        'reference_firmware': '50.41.1.0',
        'reference_image_sha256': '74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80',
        'internal_refresh_event': 0x1A,
        'emission_handler_offset': 0x4CA6C,
        'body_handler_offset': 0x47C3C,
        'body_initialization_offset': 0x5844C,
        'body_refresh_offset': 0x5B2C8,
        'wire_event_number': EVENT_NUMBER,
        'reference_wire_type': 0x30,
        'reference_inner_bytes': REFERENCE_INNER_BYTES,
        'reference_payload_bytes': REFERENCE_PAYLOAD_BYTES,
        'reference_payload_revision': REFERENCE_PAYLOAD_REVISION,
        'triplet_inner_offset': TRIPLET_OFFSET,
        'triplet_byte_pairs': [[11, 1], [12, 0]],
        'mask_bit_source_context_offsets': {
            '0': 8, '1': 15, '2': 9, '3': 10, '5': 14, '6': 11, '7': 13,
        },
        'mask_bit4_written_by_reference': False,
        'triplet_contains_r22_master_or_version_flags': False,
        'physical_summary_verified': False,
        'setter_to_refresh_linkage_verified': False,
        'refresh_latency_verified': False,
    }
