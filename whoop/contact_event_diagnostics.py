
"""Bounded contact-event source ordering evidence; never controls wearing."""
from dataclasses import dataclass
from typing import Hashable
from .packets import EventInfo


@dataclass(frozen=True)
class EventObservation:
    event_id: int
    sequence_raw: int | None
    unix: int | None
    subsec_q15: int | None
    received_at: float
    generation: int | None
    clock_revision: int | None

    @property
    def tick(self) -> int | None:
        if self.unix is None or self.unix <= 0 or self.subsec_q15 is None or not 0 <= self.subsec_q15 < 32768:
            return None
        return self.unix * 32768 + self.subsec_q15


class ContactEventShadow:
    """Compare raw source ticks inside one peer/generation/RTC-revision scope.

    Clock availability is not a verified host/band clock mapping. The shared
    8-bit sequence is retained for identity evidence only; never infer loss,
    source time, or a live wearing decision from it. The peer key is private,
    bounded to the single active scope and not included in observations.
    """

    def __init__(self):
        self._scope: tuple[Hashable, int, int] | None = None
        self._frontier: EventObservation | None = None
        self.last: EventObservation | None = None

    def observe(self, event: EventInfo, *, received_at: float, peer: Hashable | None,
                generation: int | None, clock_revision: int | None,
                clock_available: bool) -> str | None:
        row = EventObservation(event.event_id, event.sequence_raw, event.unix,
                               event.subsec_q15, received_at, generation, clock_revision)
        self.last = row
        scope = None if peer is None or generation is None or clock_revision is None else (peer, generation, clock_revision)
        qualified_clock_event = event.has_exact_framed_envelope and event.event_id in (13, 15, 16)
        if scope != self._scope or not clock_available or qualified_clock_event:
            self._scope = scope
            self._frontier = None
        if event.event_id not in (9, 10):
            return None
        # The reference contact events have an empty body. Preserve other
        # forms as observations; do not compare unsupported layouts.
        if (scope is None or not clock_available or not event.has_exact_framed_envelope
                or event.body or row.sequence_raw is None or row.tick is None):
            return "incomparable"
        previous = self._frontier
        if previous is None:
            self._frontier = row
            return "first"
        if row.tick < previous.tick:
            return "contradictory_source_regression" if row.event_id != previous.event_id else "source_time_regression"
        if row.tick == previous.tick:
            if row.event_id != previous.event_id:
                return "same_tick_conflict"
            return "repeat_compatible" if row.sequence_raw == previous.sequence_raw else "same_tick_compatible"
        self._frontier = row
        return "newer"
