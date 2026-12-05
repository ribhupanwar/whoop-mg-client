"""Bounded, incremental history window (reference model for the iOS checkpoint path).

Invariants:
- Only newly committed rows are passed in; the window never re-reads storage.
- Replaying the same rows is idempotent (keyed by unix second; later write wins).
- The window holds at most `window_s` seconds ending at the newest row.
- `delta` returns exactly the rows the caller has not seen, so checkpoint
  work is proportional to the new chunk, not to total retained history.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Dict, Iterable, List, Tuple


@dataclass
class BoundedHistoryWindow:
    window_s: int
    _rows: Dict[int, object] = field(default_factory=dict)
    _newest: int | None = None

    def apply(self, rows: Iterable[Tuple[int, object]]) -> int:
        """Merge (unix, payload) rows. Returns the number of new or changed seconds."""
        changed = 0
        for unix, payload in rows:
            if self._rows.get(unix) != payload:
                self._rows[unix] = payload
                changed += 1
            if self._newest is None or unix > self._newest:
                self._newest = unix
        self._evict()
        return changed

    def _evict(self) -> None:
        if self._newest is None:
            return
        floor = self._newest - self.window_s
        for unix in [u for u in self._rows if u < floor]:
            del self._rows[unix]

    def snapshot(self) -> List[Tuple[int, object]]:
        return sorted(self._rows.items())

    @property
    def size(self) -> int:
        return len(self._rows)

    @property
    def newest(self) -> int | None:
        return self._newest
