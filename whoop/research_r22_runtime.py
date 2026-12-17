"""Read-only models of inspected R22 reference branches, not live band policy."""
from __future__ import annotations

from .research_pip_startup import REFERENCE_SHA256

REFERENCE_FIRMWARE = "50.41.1.0"
FLAG_BASE = 0x1009D374
FLAG_BYTES = 8
RING_BYTES = 0x1324
RING_ADDRESS = 0x100CECD8
FULL_RESET_THRESHOLD_RAW = 300000
PREFERENCES = ((9, 6), (6, 5), (5, 4), (4, 3), (3, 2), (2, 1))


def reference_internal_snapshot(flags: bytes, post_processing_state: int) -> dict:
    """Project a supplied raw 8-byte internal block, never named GET values.

    State is supplied at the subsequent writer check, after any processing
    step, not at entry. This models only the inspected normal caller path
    with valid writer arguments, not actual publication or available samples.
    """
    if type(flags) is not bytes or len(flags) != FLAG_BYTES:
        raise ValueError("expected eight raw internal bytes")
    if type(post_processing_state) is not int or not 0 <= post_processing_state <= 255:
        raise ValueError("expected raw post-processing state byte")
    processing = flags[7] == 0 or flags[4] != 0
    preference = next((tag for tag, offset in PREFERENCES if flags[offset]), 1) if flags[0] else None
    tag5_candidate = None if preference != 5 else (5 if post_processing_state == 1 else 4)
    return {
        "reference_firmware": REFERENCE_FIRMWARE,
        "reference_image_sha256": REFERENCE_SHA256,
        "raw_flag_block_address": hex(FLAG_BASE),
        "processing_branch_permitted": processing,
        "r22_preparation_preference": preference,
        "tag5_writer_or_fallback_candidate": tag5_candidate,
        "r26_selected_record_copy_branch": processing and post_processing_state == 1,
        "runtime_snapshot_verified": False,
        "persistent_policy_mapping_verified": False,
        "publication_verified": False,
    }


def full_reset_gap_condition(current: int, previous: int) -> bool:
    """Literal signed 64-bit subtraction/compare at 0x60352..0x60368.

    The counter's clock source and units are not established. Not an elapsed
    seconds calculation, device reset command, or replay classification rule.
    """
    for v in (current, previous):
        if type(v) is not int or not 0 <= v < 1 << 64:
            raise ValueError("expected unsigned 64-bit raw counter word")
    delta = (current - previous) & ((1 << 64) - 1)
    if delta >= 1 << 63:
        delta -= 1 << 64
    return delta > FULL_RESET_THRESHOLD_RAW


def reference_reset_effect(raw_state: bytes, *, full: bool) -> bytes:
    """Model the two static memory writes on a supplied copy, not firmware IO."""
    if type(raw_state) is not bytes or len(raw_state) != RING_BYTES or type(full) is not bool:
        raise ValueError("expected exact raw ring state and reset kind")
    if full:
        result = bytearray(RING_BYTES)
        result[6:8] = (0x438).to_bytes(2, "little")
    else:
        result = bytearray(raw_state)
        result[4] = 0
        result[6:8] = b"\0\0"
    return bytes(result)
