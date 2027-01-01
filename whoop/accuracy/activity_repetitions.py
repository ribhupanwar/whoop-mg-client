"""Research-only causal hysteresis counter for a preselected exercise signal."""
from dataclasses import dataclass
import math


@dataclass(frozen=True)
class Repetition:
    start: int
    peak: int
    end: int


class RepetitionReference:
    """Count low-high-low cycles on contiguous samples in caller clock units.

    Caller must qualify the signal, select its axis/polarity, and set thresholds
    for the exercise. This is not an exercise classifier or universal rep counter.
    Missing/invalid samples and exercise boundaries discard partial cycles.
    """
    def __init__(self, *, low, high, minimum, maximum):
        if not all(map(math.isfinite,(low,high))) or low>=high or not 0<minimum<=maximum:
            raise ValueError('invalid repetition policy')
        self.low,self.high,self.minimum,self.maximum=low,high,minimum,maximum
        self.previous=None
        self.reset()

    def reset(self):
        self.start=self.peak=None

    def consume(self, tick, value, *, valid=True):
        if not isinstance(tick,int) or tick<0 or (self.previous is not None and tick<=self.previous):
            raise ValueError('invalid sample order')
        if self.previous is not None and tick!=self.previous+1:
            self.reset()
        self.previous=tick
        if not valid or value is None or not math.isfinite(value):
            self.reset()
            return None
        if self.start is not None and tick-self.start>self.maximum:
            self.reset()
        if value<=self.low:
            event=None
            if self.start is not None and self.peak is not None and tick-self.start>=self.minimum:
                event=Repetition(self.start,self.peak,tick)
            self.start,self.peak=tick,None
            return event
        if self.start is not None and self.peak is None and value>=self.high:
            self.peak=tick
        return None
