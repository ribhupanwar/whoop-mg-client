"""Research-only WHOOP history clock correlation and collision diagnostics.

No production timestamp mutation, identity inference, or metric changes.
A wall-clock collision is not proof that two device records are duplicates.
"""
from dataclasses import dataclass
from collections import defaultdict
from typing import Optional


@dataclass(frozen=True)
class ClockAnchor:
    session_id: str
    device_second: int
    wall_second: int

    @property
    def offset_seconds(self) -> int:
        return self.wall_second - self.device_second


@dataclass(frozen=True)
class RawHistoryObservation:
    session_id: str
    delivery_id: str
    device_second: int
    record_index: int
    raw_sha256: str


@dataclass(frozen=True)
class MappedHistoryObservation:
    observation: RawHistoryObservation
    estimated_wall_second: int
    mapping: str


def map_constant_offset(
    observation: RawHistoryObservation, anchor: ClockAnchor
) -> MappedHistoryObservation:
    """One anchor per offload: constant-offset *estimate*, not drift correction."""
    if observation.session_id != anchor.session_id:
        raise ValueError("clock anchor must belong to observation session")
    return MappedHistoryObservation(
        observation, observation.device_second + anchor.offset_seconds,
        "single_anchor_constant_offset",
    )


def wall_second_collisions(
    mapped: list[MappedHistoryObservation],
) -> dict[int, list[MappedHistoryObservation]]:
    """Report ambiguity without dropping raw observations or asserting identity."""
    grouped = defaultdict(list)
    for row in mapped:
        grouped[row.estimated_wall_second].append(row)
    return {second: rows for second, rows in grouped.items() if len(rows) > 1}


def cross_session_index_disagreements(
    observations: list[RawHistoryObservation],
) -> dict[int, list[RawHistoryObservation]]:
    """Index collisions with different device time/hash: counter is not a proven key."""
    grouped = defaultdict(list)
    for row in observations:
        grouped[row.record_index].append(row)
    return {
        idx: rows for idx, rows in grouped.items()
        if len({(r.device_second, r.raw_sha256) for r in rows}) > 1
        and len({r.session_id for r in rows}) > 1
    }
