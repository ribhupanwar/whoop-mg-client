"""Causal fixed-window activity grouping, research only; never saves workouts."""
from dataclasses import dataclass

TARGETS = frozenset(('walking', 'stairs', 'cycling', 'running'))


@dataclass(frozen=True)
class Event:
    kind: str
    label: str
    start: int
    end: int
    observed_at: int
    reason: str | None = None


class OnlineActivityReference:
    """Indices are in caller clock units; events are emitted at window receipt.

    None means valid classifier abstention, not missing data. A known
    non-target, invalid data or discontinuity is a hard boundary. EOF is
    explicitly not evidence that a live workout ended.
    """
    def __init__(self, width=500, minimum=2, bridge=1):
        if width <= 0 or minimum < 1 or bridge < 0:
            raise ValueError('invalid episode policy')
        self.width, self.minimum, self.bridge = width, minimum, bridge
        self.previous = None
        self.run = None
        self.count = self.pauses = 0
        self.closed = False

    def _event(self, kind, observed_at, reason=None):
        label, start, end = self.run
        return Event(kind, label, start, end, observed_at, reason)

    def _end(self, observed_at, reason):
        out = ([self._event('ended', observed_at, reason)]
               if self.run is not None and self.count >= self.minimum else [])
        self.run = None
        self.count = self.pauses = 0
        return out

    def consume(self, start, end, label, valid=True):
        if (self.closed or start < 0 or end-start != self.width or
                (self.previous is not None and start < self.previous)):
            raise ValueError('invalid window order, width or closed stream')
        out = []
        if self.previous is not None and start != self.previous:
            out += self._end(end, 'gap')
        self.previous = end
        if not valid:
            out += self._end(end, 'invalid')
        elif label in TARGETS:
            if self.run is None or self.run[0] != label:
                out += self._end(end, 'competing')
                self.run = (label, start, end)
                self.count = 1
            else:
                was_paused = self.pauses > 0
                self.run = (label, self.run[1], end)
                self.count += 1
                if was_paused and self.count > self.minimum:
                    out.append(self._event('resumed', end))
            self.pauses = 0
            if self.count == self.minimum:
                out.append(self._event('confirmed', end))
        elif label is not None:
            out += self._end(end, 'non_target')
        elif self.run is not None:
            if self.pauses < self.bridge:
                self.pauses += 1
                if self.pauses == 1 and self.count >= self.minimum:
                    out.append(self._event('paused', end))
            else:
                out += self._end(end, 'pause_limit')
        return out

    def finish(self):
        """Offline replay closure; never use this to claim a live end."""
        self.closed = True
        return self._end(self.previous, 'stream_end') if self.previous is not None else []
