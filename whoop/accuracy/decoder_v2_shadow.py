"""Decoder V2 shadow classifier: validated envelope, conservative layout evidence.

Research-only: never publishes a physiological metric, never sends BLE commands.
Unknown layouts are archived as raw bytes, not guessed into known structures.
"""
from __future__ import annotations

from dataclasses import dataclass
from enum import Enum

from whoop.accuracy.gen5_frame_validation import decode_frame


class Verdict(str, Enum):
    INVALID = "invalid"
    KNOWN_ENVELOPE = "known_envelope_unknown_layout"
    KNOWN_LAYOUT = "known_layout"
    EXPERIMENTAL = "experimental"


@dataclass(frozen=True)
class DecodeEvidence:
    verdict: Verdict
    revision: int | None
    inner: bytes
    reason: str
    firmware: str | None = None


# These lengths describe observed *inner* frame families, not all firmware revisions.
# A matching length never proves semantic correctness of any sensor field.
INNER_LENGTHS = {18: 124, 20: 2128, 21: 1232, 22: 176, 26: 76}


def inspect_wire(wire: bytes, firmware: str | None = None) -> DecodeEvidence:
    try:
        frame = decode_frame(wire)
    except (ValueError, TypeError) as exc:
        return DecodeEvidence(Verdict.INVALID, None, b"", str(exc), firmware)
    inner = frame.inner
    revision = inner[1] if len(inner) > 1 and inner[0] in (0x2B, 0x2F) else None
    if revision is None:
        return DecodeEvidence(Verdict.KNOWN_ENVELOPE, None, inner,
                              "valid CRC; unknown inner family", firmware)
    if revision in (51, 52):
        return DecodeEvidence(Verdict.EXPERIMENTAL, revision, inner,
                              "no independently verified hardware layout", firmware)
    if revision not in INNER_LENGTHS or len(inner) != INNER_LENGTHS[revision]:
        return DecodeEvidence(Verdict.KNOWN_ENVELOPE, revision, inner,
                              "unsupported revision or length; preserve raw", firmware)
    if revision == 22:
        # Only version-9/subversion-0 queued optical and known tagged layouts
        # have independently characterized field boundaries in STRAP.
        tag, sub = inner[13], inner[14]
        if sub != 0 or tag not in (1, 2, 3, 4, 5, 6, 9):
            return DecodeEvidence(Verdict.KNOWN_ENVELOPE, revision, inner,
                                  "unknown V22 tag/subversion; preserve raw", firmware)
        if tag == 9 and inner[133] > 5:
            return DecodeEvidence(Verdict.KNOWN_ENVELOPE, revision, inner,
                                  "unknown V22 queued channel; preserve raw", firmware)
    return DecodeEvidence(Verdict.KNOWN_LAYOUT, revision, inner,
                          "structural layout only; sensor meaning unverified", firmware)
