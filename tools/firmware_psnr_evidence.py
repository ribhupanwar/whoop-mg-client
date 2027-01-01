"""Research-only pSNR console and paired V18 byte evidence.

Pinned 50.41.1.0 firmware logs signed pSNR A/B and a raw switching state.
The internal producer-to-wire mapping is not yet established. The caller
must independently establish CRC validity, provenance, and time alignment
before comparing a console observation to a V18 inner record. No scoring,
calibration, automatic time matching, or decoder acceptance changes.
"""
from __future__ import annotations

import re
from dataclasses import dataclass

FIRMWARE_SHA256 = "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"
_LINE = re.compile(
    r"(?:(?:(?P<prefix_id>[0-9]{1,10}),[ \t]*)?(?P<clock>[0-9]{1,20}):[ \t]*)?"
    r"SIGPROC: pSNR A (?P<a>-?[0-9]{1,3}), pSNR B (?P<b>-?[0-9]{1,3}), "
    r"hr_switching_state (?P<state>[0-9]{1,3})"
)


@dataclass(frozen=True)
class PSNRLogEvidence:
    clock_raw: int | None
    a_raw: int
    b_raw: int
    switching_state_raw: int
    prefix_id_raw: int | None = None

    @property
    def a_available(self) -> int | None:
        return None if self.a_raw == -128 else self.a_raw

    @property
    def b_available(self) -> int | None:
        return None if self.b_raw == -128 else self.b_raw


def parse_psnr(line: str) -> PSNRLogEvidence | None:
    """Parse the complete pinned firmware log format; reject fragments."""
    if not isinstance(line, str) or len(line) > 256:
        return None
    m = _LINE.fullmatch(line.strip())
    if m is None:
        return None
    a, b, state = (int(m[k]) for k in ("a", "b", "state"))
    clock = int(m["clock"]) if m["clock"] is not None else None
    prefix_id = int(m["prefix_id"]) if m["prefix_id"] is not None else None
    if prefix_id is not None and prefix_id > 0xFFFFFFFF:
        return None
    if not (-128 <= a <= 127 and -128 <= b <= 127 and 0 <= state <= 255):
        return None
    if clock is not None and clock > 0xFFFFFFFFFFFFFFFF:
        return None
    return PSNRLogEvidence(clock, a, b, state, prefix_id)


@dataclass(frozen=True)
class PairedPSNRComparison:
    inner100_signed: int
    inner101_signed: int
    order_evidence: str


def compare_paired_v18(observation: PSNRLogEvidence, inner: bytes) -> PairedPSNRComparison | None:
    """Compare two candidate orders for one independently aligned pair.

    Equal values and unavailable codes cannot distinguish field order.
    This does not authenticate a capture or prove a general wire mapping.
    """
    if len(inner) != 112 or inner[:2] not in (b"\x2f\x12", b"\x2b\x12"):
        return None
    x, y = (int.from_bytes(inner[i:i + 1], "little", signed=True) for i in (100, 101))
    a, b = observation.a_raw, observation.b_raw
    if -128 in (a, b, x, y):
        result = "unavailable"
    elif (x, y) == (a, b) == (b, a):
        result = "indistinguishable"
    elif (x, y) == (a, b):
        result = "a_then_b"
    elif (x, y) == (b, a):
        result = "b_then_a"
    else:
        result = "mismatch"
    return PairedPSNRComparison(x, y, result)
