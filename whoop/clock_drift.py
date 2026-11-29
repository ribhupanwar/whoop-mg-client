"""Clock drift detection and crystal drift bound monitoring.

Derived from Sixteen 2.0.11 clean-room reverse engineering:
- "agrees with this phone by %d s, which no honest crystal drift explains.
   Timestamp drops will not count toward the ingest quarantine while this holds,
   and SET_CLOCK is postponed."
- `whoop.clockDriftSec`

Physical justification:
Wearable 32.768 kHz quartz crystals have standard tolerances of ~20 ppm, drifting
at most 1-2 seconds per day (<60 seconds per month). Clock discrepancies exceeding
300 seconds indicate clock uninitialization, NTP steps, or timezone corruption.
Anomalous drift must not route historical samples into ingest quarantine, and
SET_CLOCK must be postponed while offloads are in flight to prevent timestamp tearing.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Optional


@dataclass(frozen=True)
class ClockDriftObservation:
    phone_unix: int
    strap_unix: int
    drift_seconds: int
    is_crystal_drift_plausible: bool
    should_quarantine_timestamp_drops: bool
    should_postpone_set_clock: bool


class ClockDriftDetector:
    """Monitors clock divergence between phone clock and strap RTC."""

    DEFAULT_MAX_CRYSTAL_DRIFT_SECONDS = 300

    def __init__(self, max_crystal_drift_seconds: int = DEFAULT_MAX_CRYSTAL_DRIFT_SECONDS) -> None:
        self.max_crystal_drift_seconds = max_crystal_drift_seconds
        self.last_drift_seconds: Optional[int] = None
        self.last_observation: Optional[ClockDriftObservation] = None

    def observe(self, phone_unix: int, strap_unix: int, is_offload_active: bool = False) -> ClockDriftObservation:
        """Evaluate clock difference between host and wearable peripheral.

        Parameters:
            phone_unix: Host system epoch timestamp (seconds).
            strap_unix: Wearable strap RTC epoch timestamp (seconds).
            is_offload_active: Whether a historical BLE drain is currently active.

        Returns:
            ClockDriftObservation indicating plausibility and gating actions.
        """
        drift = phone_unix - strap_unix
        self.last_drift_seconds = drift

        abs_drift = abs(drift)
        is_plausible = abs_drift <= self.max_crystal_drift_seconds

        # If clock drift exceeds what physical crystal oscillation can produce:
        # 1. Do NOT count timestamp mismatches toward ingest quarantine (anomalous timebase, not corrupt records).
        # 2. Postpone SET_CLOCK if an offload is active, or if drift is anomalous, to avoid corrupting bank order.
        should_quarantine = is_plausible
        should_postpone = is_offload_active or (not is_plausible)

        obs = ClockDriftObservation(
            phone_unix=phone_unix,
            strap_unix=strap_unix,
            drift_seconds=drift,
            is_crystal_drift_plausible=is_plausible,
            should_quarantine_timestamp_drops=should_quarantine,
            should_postpone_set_clock=should_postpone,
        )
        self.last_observation = obs
        return obs

    def reset(self) -> None:
        """Reset detector state across BLE disconnections."""
        self.last_drift_seconds = None
        self.last_observation = None
