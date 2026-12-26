"""Shadow-only attribution of *observation timestamps*, never scores or elapsed duration.

One input minute per JSON line; one selected device and evidence stream per input.
An explicit [] is a known empty window list; null is unknown. Inputs are UTC Unix
seconds as in the Gen5 UInt32 header. Window endpoints are inclusive like Stress V2.
No production import, archive access, or writes.
"""
import json
import sys

MAX_UNIX = 0xFFFFFFFF
CONTEXTS = ("outside", "sleep", "workout", "overlap")


def _unix(value):
    if type(value) is not int or not 0 <= value <= MAX_UNIX:
        raise ValueError("expected uint32 Unix second")
    return value


def _bounds(windows):
    if windows is None:
        return None
    if not isinstance(windows, list):
        raise ValueError("window list must be explicit; use null if unknown")
    out = []
    for pair in windows:
        if not isinstance(pair, list) or len(pair) != 2:
            raise ValueError("window requires [start,end]")
        start, end = map(_unix, pair)
        if end < start:
            raise ValueError("window end before start")
        out.append((start, end))
    return out


def compare(minute_start, observation_unix, sleep_windows, workout_windows):
    """Compare bin-start assignment with observed membership for the same support."""
    start = _unix(minute_start)
    if start % 60:
        raise ValueError("minute_start is not Unix-minute aligned")
    if not isinstance(observation_unix, list):
        raise ValueError("exact seconds required, not a scalar duration")
    seconds = {_unix(value) for value in observation_unix}
    if any(not start <= second < start + 60 for second in seconds):
        raise ValueError("observation outside its minute")
    sleep, workout = map(_bounds, (sleep_windows, workout_windows))
    result = {"observations": len(seconds), "unobserved": 60 - len(seconds)}
    if sleep is None or workout is None:
        return dict(result, minute_start_assignment=None, observed_assignment=None,
                    context="unknown_windows", single_observed_context=None)

    def context(second):
        asleep = any(a <= second <= b for a, b in sleep)
        exercising = any(a <= second <= b for a, b in workout)
        return CONTEXTS[int(asleep) + 2 * int(exercising)]

    old, new = dict.fromkeys(CONTEXTS, 0), dict.fromkeys(CONTEXTS, 0)
    old[context(start)] = len(seconds)
    for second in seconds:
        new[context(second)] += 1
    kinds = [key for key, count in new.items() if count]
    label = "no_observations" if not kinds else kinds[0] if len(kinds) == 1 else "mixed"
    return dict(result, minute_start_assignment=old, observed_assignment=new, context=label,
                single_observed_context=label if label in CONTEXTS[:3] else None)


if __name__ == "__main__":
    for line_number, line in enumerate(sys.stdin, 1):
        try:
            print(json.dumps(compare(**json.loads(line)), sort_keys=True))
        except (ValueError, TypeError) as exc:
            sys.exit(f"line {line_number}: {exc}")
