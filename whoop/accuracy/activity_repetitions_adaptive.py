"""Research-only causal adaptive hysteresis. No production caller."""
from collections import deque
import math

from whoop.accuracy.activity_repetitions import Repetition


class AdaptiveRepetitionReference:
    """Prior-sample quantiles, bounded by train-only policy.

    Latch both thresholds when arming; do not move them mid-peak.
    Reset history and partial cycles on missing/invalid samples.
    Clock must advance by one sample; no interpolation.
    """
    def __init__(self, *, low, high, minimum, maximum, lookback):
        if (not all(map(math.isfinite, (low, high))) or low >= high
                or not 0 < minimum <= maximum or not isinstance(lookback, int)
                or lookback < 20):
            raise ValueError("invalid adaptive policy")
        self.low, self.high = low, high
        self.minimum, self.maximum = minimum, maximum
        self.history = deque(maxlen=lookback)
        self.warmup = min(lookback, 20)
        self.previous = None
        self.reset()

    def reset(self):
        self.history.clear()
        self.start = self.peak = None
        self.latched_low, self.latched_high = self.low, self.high

    def thresholds(self):
        if len(self.history) < self.warmup:
            return self.low, self.high
        past = sorted(self.history)
        a = past[math.ceil(len(past) * .1) - 1]
        b = past[math.ceil(len(past) * .9) - 1]
        span = 2 * (self.high - self.low)
        mid = (self.low + self.high) / 2
        s = min(2 * span, max(.5 * span, b - a))
        c = min(mid + span, max(mid - span, (a + b) / 2))
        return c - s / 4, c + s / 4

    def consume(self, tick, value, *, valid=True):
        if (not isinstance(tick, int) or tick < 0
                or (self.previous is not None and tick <= self.previous)):
            raise ValueError("invalid sample order")
        if self.previous is not None and tick != self.previous + 1:
            self.reset()
        self.previous = tick
        if not valid or value is None or not math.isfinite(value):
            self.reset()
            return None
        low, high = self.thresholds()
        result = None
        if self.start is not None and tick - self.start > self.maximum:
            self.start = self.peak = None
        if self.start is not None and self.peak is not None and value <= self.latched_low:
            if tick - self.start >= self.minimum:
                result = Repetition(self.start, self.peak, tick)
            self.start = self.peak = None
        if self.peak is None:
            if value <= low:
                self.start = tick
                self.latched_low, self.latched_high = low, high
            elif self.start is not None and value >= self.latched_high:
                self.peak = tick
        self.history.append(value)
        return result
