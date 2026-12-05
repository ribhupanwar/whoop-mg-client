"""Bounded, incremental history window (reference model for the iOS checkpoint path).

Invariants:
- Only newly committed rows are passed in; the window never re-reads storage.
- Duplicate seconds use a preference rule, never last-write-wins. The default rule
  `historical_record_prefers` mirrors HistoricalRecordSelection.prefers in
  ios/Strap/Protocol/V18Record.swift (commit on main). Keep the two in step.
- The window holds at most `window_s` seconds ending at the newest stored row.
- `newest` moves only when a row is stored, matching the Swift implementation.
"""

from __future__ import annotations

from typing import Callable, Dict, Iterable, List, Mapping, Optional, Tuple

# Mirrors V18Decoder (ios/Strap/Protocol/V18Record.swift). Python health.py uses
# different RR bounds; this module intentionally follows the Swift selector.
HR_MIN = 25
HR_MAX = 230
RR_MIN_MS = 200
RR_MAX_MS = 3000

Record = Mapping[str, object]
Prefers = Callable[[Record, Record], bool]


def _hr_valid(hr: int) -> bool:
    return HR_MIN <= hr <= HR_MAX


def _valid_rr(rr: Iterable[int]) -> int:
    return sum(1 for v in rr if RR_MIN_MS <= v <= RR_MAX_MS)


def _richness(rec: Record) -> int:
    return ((rec.get("dynamic_accel_g") is not None)
            + (rec.get("step_cadence") is not None)
            + (rec.get("skin_temp_c") is not None))


def historical_record_prefers(candidate: Record, stored: Record) -> bool:
    """True when `candidate` should replace `stored` for the same second.

    Tier order mirrors HistoricalRecordSelection.prefers exactly.
    """
    c_hr, s_hr = int(candidate["heart_rate"]), int(stored["heart_rate"])
    c_valid, s_valid = _hr_valid(c_hr), _hr_valid(s_hr)
    if c_valid != s_valid:
        return c_valid
    if c_hr == 0 and s_hr == 0:
        c_rich, s_rich = _richness(candidate), _richness(stored)
        if c_rich != s_rich:
            return c_rich > s_rich
    c_rr = list(candidate.get("rr_intervals_ms") or [])
    s_rr = list(stored.get("rr_intervals_ms") or [])
    c_valid_rr, s_valid_rr = _valid_rr(c_rr), _valid_rr(s_rr)
    if c_valid_rr != s_valid_rr:
        return c_valid_rr > s_valid_rr
    c_invalid, s_invalid = len(c_rr) - c_valid_rr, len(s_rr) - s_valid_rr
    if c_invalid != s_invalid:
        return c_invalid < s_invalid
    c_motion = candidate.get("dynamic_accel_g") is not None
    s_motion = stored.get("dynamic_accel_g") is not None
    if c_motion != s_motion:
        return c_motion
    c_idx, s_idx = candidate.get("record_index"), stored.get("record_index")
    if c_idx != s_idx and c_idx is not None and s_idx is not None:
        return c_idx < s_idx
    return False


class BoundedHistoryWindow:
    def __init__(self, window_s: int, prefers: Prefers = historical_record_prefers) -> None:
        self.window_s = window_s
        self._prefers = prefers
        self._rows: Dict[int, Record] = {}
        self._newest: Optional[int] = None

    def apply(self, rows: Iterable[Tuple[int, Record]]) -> int:
        """Merge (unix, record) rows. Returns the number of seconds stored or replaced."""
        changed = 0
        for unix, rec in rows:
            stored = self._rows.get(unix)
            if stored is not None and not self._prefers(rec, stored):
                continue
            self._rows[unix] = rec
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

    def snapshot(self) -> List[Tuple[int, Record]]:
        return sorted(self._rows.items())

    @property
    def size(self) -> int:
        return len(self._rows)

    @property
    def newest(self) -> Optional[int]:
        return self._newest
