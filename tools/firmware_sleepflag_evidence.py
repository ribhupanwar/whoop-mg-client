"""Research-only evidence views for the pinned firmware 50.41.1.0 SLEEPFLAG routine.

The word is the internal uint32 passed to file-offset 0x66bbc, NOT a V18
wire word. Do not use these functions for scoring or name wire states from
this evidence alone. The current band uses a different firmware build.
"""
from __future__ import annotations

import math
import re
from dataclasses import dataclass

FIRMWARE_SHA256 = "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"
STATIC_LOAD_DELTA = 0x49000
SLEEPFLAG_FILE_OFFSET = 0x66BBC
INTERNAL_STATE_MASK = 0x60000000
INTERNAL_STATES = ("WAKE", "STILL", "SLEEP", "UP")

# Exact transition/field combinations linked through the firmware literal pools.
_TRANSITIONS = {
    ("WAKE", "STILL"): ("short", "short"),
    ("STILL", "SLEEP"): ("long", "long"),
    ("STILL", "WAKE"): ("short", "long"),
    ("SLEEP", "UP"): ("short", "long"),
    ("UP", "SLEEP"): ("long", "long"),
    ("UP", "WAKE"): ("long", "long"),
}
_LINE = re.compile(
    r"(?:[0-9]{1,10},\s*[0-9]{1,20}:\s*|[0-9]{1,20}:\s*)?"
    r"SLEEPFLAG: moving from state '([A-Z]+)' to '([A-Z]+)', "
    r"cnt = ([0-9]{1,10}), motion_(short|long) = "
    r"(-?[0-9]{1,12}(?:\.[0-9]{1,12})?), "
    r"pos_changed_(short|long) = ([0-9]{1,10})"
)


@dataclass(frozen=True)
class SleepFlagLogEvidence:
    from_state: str
    to_state: str
    state_count: int
    motion_window: str
    motion_raw: float
    position_window: str
    position_changes: int


def decode_internal_state(word: int) -> str:
    """Decode bits 29-30 of the verified *internal* status word only."""
    if type(word) is not int or not 0 <= word <= 0xFFFFFFFF:
        raise ValueError("expected an unsigned 32-bit internal status word")
    return INTERNAL_STATES[(word & INTERNAL_STATE_MASK) >> 29]


def parse_transition(line: str) -> SleepFlagLogEvidence | None:
    """Recognize complete known firmware log messages, never partial fragments."""
    if not isinstance(line, str) or len(line) > 512:
        return None
    m = _LINE.fullmatch(line.strip())
    if m is None:
        return None
    old, new, count, motion_window, motion, pos_window, changes = m.groups()
    if _TRANSITIONS.get((old, new)) != (motion_window, pos_window):
        return None
    count_int, changes_int, motion_float = int(count), int(changes), float(motion)
    if count_int > 0x7FFFFFFF or changes_int > 0x7FFFFFFF or not math.isfinite(motion_float):
        return None
    return SleepFlagLogEvidence(old, new, count_int, motion_window, motion_float,
                                pos_window, changes_int)
