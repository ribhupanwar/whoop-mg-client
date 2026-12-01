"""Research-only VO2max tier switching. NOT a WHOOP model or clinical estimate.

Caller supplies independently validated passive and GPS predictions; this module
only applies eligibility, historical lookback, calibration, and continuity.
No BLE or production metric changes.
"""
from dataclasses import dataclass
from datetime import date
from math import exp, isfinite
from typing import Optional


@dataclass(frozen=True)
class VO2Input:
    day: date
    passive: Optional[float]
    gps: Optional[float] = None
    recoveries_21d: int = 0
    last_qualifying_gps_run: Optional[date] = None
    lab_value: Optional[float] = None
    lab_model_at_test: Optional[float] = None


@dataclass(frozen=True)
class VO2Result:
    value: Optional[float]
    tier: str
    reason: str


class VO2Shadow:
    """Stateful chronological research evaluator; no persistence or production output."""

    def __init__(self, gps_lookback_days: int = 90, decay_days: float = 60.0):
        if gps_lookback_days <= 0 or decay_days <= 0:
            raise ValueError("positive lookback and decay required")
        self.gps_lookback_days = gps_lookback_days
        self.decay_days = decay_days
        self.last_day: Optional[date] = None
        self.last_active_offset: Optional[float] = None
        self.last_active_day: Optional[date] = None
        self.lab_offset: Optional[float] = None

    @staticmethod
    def _valid(x: Optional[float]) -> bool:
        return x is not None and isfinite(x) and 10 <= x <= 100

    def evaluate(self, x: VO2Input) -> VO2Result:
        if self.last_day is not None and x.day < self.last_day:
            raise ValueError("observations must be chronological")
        self.last_day = x.day
        if x.lab_value is not None or x.lab_model_at_test is not None:
            if not (self._valid(x.lab_value) and self._valid(x.lab_model_at_test)):
                raise ValueError("lab anchor needs plausible lab value and model-at-test")
            self.lab_offset = x.lab_value - x.lab_model_at_test
        if x.recoveries_21d < 14:
            return VO2Result(None, "unavailable", "fewer than 14 recoveries in 21 days")
        if not self._valid(x.passive):
            return VO2Result(None, "unavailable", "missing valid passive prediction")
        active = False
        if x.last_qualifying_gps_run is not None:
            age = (x.day - x.last_qualifying_gps_run).days
            active = 0 <= age <= self.gps_lookback_days and self._valid(x.gps)
        if active:
            base = x.gps
            self.last_active_offset = x.gps - x.passive
            self.last_active_day = x.day
            tier = "gps"
        else:
            base = x.passive
            tier = "passive"
            if self.last_active_offset is not None and self.last_active_day is not None:
                days = max(0, (x.day - self.last_active_day).days)
                base += self.last_active_offset * exp(-days / self.decay_days)
                tier = "passive-bridged"
        if self.lab_offset is not None:
            base += self.lab_offset
            tier += "+lab"
        return VO2Result(round(base, 2), tier, "research estimate; not WHOOP parity or lab validated")
