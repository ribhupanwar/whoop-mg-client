"""Passive Gen5 history metadata shape evidence, not a transfer validator.

An observed layout is not proof of a valid marker, burst membership, or a
durable receipt. In particular, the 0x31/0x04 revision-bearing START layout
and HISTORY_COMPLETE payload have not been verified against real wire data.
Do not use this inspector for ACK/trim admission or clock calibration.
"""
from enum import Enum


class HistoryMarkerShape(str, Enum):
    NOT_METADATA = "not_metadata"
    TRUNCATED_HEADER = "truncated_header"
    START_LEGACY_OBSERVED_LENGTH = "start_legacy_observed_length"
    START_LEGACY_TRUNCATED = "start_legacy_truncated"
    START_LEGACY_UNVERIFIED_LENGTH = "start_legacy_unverified_length"
    END_TRUNCATED = "end_truncated"
    END_PREFIX_WITHOUT_WIRE_PADDING = "end_prefix_without_wire_padding"
    END_OBSERVED_PADDED_LENGTH = "end_observed_padded_length"
    END_NONZERO_PADDING = "end_nonzero_padding"
    END_UNVERIFIED_LENGTH = "end_unverified_length"
    COMPLETE_UNVERIFIED = "complete_unverified"
    SEMVER_START_UNVERIFIED = "semver_start_unverified"
    UNKNOWN_SUBTYPE = "unknown_subtype"


def inspect_history_marker_shape(inner: bytes) -> HistoryMarkerShape:
    """Classify only a bounded envelope shape; do not decode or expose a token.

    Evidence for the 40-byte legacy START and the 24-byte padded END is
    documented in docs/research/HISTORY_MARKER_SHAPES_20261225.md.
    The byte at offset 1 is a sequence number, not a revision.
    """
    shape = HistoryMarkerShape
    if not inner or inner[0] != 0x31:
        return shape.NOT_METADATA
    length = len(inner)
    if length < 3:
        return shape.TRUNCATED_HEADER
    subtype = inner[2]
    if subtype == 1:
        if length < 40:
            return shape.START_LEGACY_TRUNCATED
        return (shape.START_LEGACY_OBSERVED_LENGTH if length == 40
                else shape.START_LEGACY_UNVERIFIED_LENGTH)
    if subtype == 2:
        if length < 21:
            return shape.END_TRUNCATED
        # Unknown longer layouts must stay unknown, even if filled with zero.
        # Do not scan or retain an arbitrary-length suffix.
        if length > 24:
            return shape.END_UNVERIFIED_LENGTH
        if any(inner[21:]):
            return shape.END_NONZERO_PADDING
        if length == 21:
            return shape.END_PREFIX_WITHOUT_WIRE_PADDING
        if length == 24:
            return shape.END_OBSERVED_PADDED_LENGTH
        return shape.END_UNVERIFIED_LENGTH
    if subtype == 3:
        return shape.COMPLETE_UNVERIFIED
    if subtype == 4:
        return shape.SEMVER_START_UNVERIFIED
    return shape.UNKNOWN_SUBTYPE
