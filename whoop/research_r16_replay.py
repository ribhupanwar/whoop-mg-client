"""Passive R16 live/history replay diagnostics, scoped to one device/session.

Source hypothesis: https://github.com/ryanbr/noop/issues/2882
Reported live and stored frames differ only in packet type and CRC on one MG.
Do not infer clinical ECG, calibrated units, or enable acquisition commands.
"""
from dataclasses import dataclass
from typing import Iterable

from .framing import INBOUND_MARKER, parse_frame
from .records import decode_r16


@dataclass(frozen=True)
class R16ReplayParity:
    matched: int
    mismatched: int
    live_only: int
    stored_only: int
    duplicates: int
    conflicts: int
    rejected: int
    live_samples: int
    stored_samples: int


def compare_r16_replay(frames: Iterable[bytes]) -> R16ReplayParity:
    """Compare complete inbound frames from one known device and capture session.

    Reject CRC-invalid frames. Match exact record identity (clock, fraction,
    index), never arrival time. Exclude conflicting duplicates from comparison.
    No interpolation, calibration or sensor activation.
    """
    streams = {0x2B: {}, 0x2F: {}}
    conflicts = set()
    duplicates = rejected = 0
    for frame in frames:
        inner = parse_frame(frame)
        if inner is None or frame[4:6] != INBOUND_MARKER:
            rejected += 1
            continue
        packet = decode_r16(inner)
        if packet is None:
            rejected += 1
            continue
        h = packet.header
        key = (h.unix, h.subsec_q15, h.record_index)
        stream = streams[packet.packet_type]
        value = (inner[1:], len(packet.samples))
        if key in stream:
            if stream[key] == value:
                duplicates += 1
            else:
                conflicts.add(key)
            continue
        stream[key] = value
    live, stored = streams[0x2B], streams[0x2F]
    lk, sk = set(live) - conflicts, set(stored) - conflicts
    paired = lk & sk
    matched = sum(live[k] == stored[k] for k in paired)
    return R16ReplayParity(
        matched, len(paired) - matched, len(lk - sk), len(sk - lk),
        duplicates, len(conflicts), rejected,
        sum(live[k][1] for k in lk), sum(stored[k][1] for k in sk),
    )
