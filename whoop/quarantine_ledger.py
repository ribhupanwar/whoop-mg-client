"""Clean-room implementation of Ingest Quarantine Ledger.

Reverse engineered from Sixteen 2.0.11:
  "Historical backfill refused: ingest quarantine still holds (raised %s)"
  "Ingest quality recovered: this pass decoded normally, clearing the quarantine stamp."
  "Timestamp drops will not count toward the ingest quarantine while this holds, and SET_CLOCK is postponed."
  Telemetry fields: droppedImplausible, undecoded, rrBundlesRejected, ingestQuarantined.
"""

from enum import Enum
from typing import Optional


class QuarantineReason(str, Enum):
    CORRUPT_FRAMES = "corruptFrames"
    TRUNCATED_PAYLOAD = "truncatedPayload"
    INVALID_VERSION = "invalidVersion"
    ANOMALOUS_DRIFT = "anomalousDrift"
    EXCESSIVE_REJECTIONS = "excessiveRejections"


class IngestQuarantineLedger:
    """Tracks frame decoding drop counts, quarantine state, and per-pass cap enforcement."""

    DEFAULT_PASS_CAP: int = 500

    def __init__(self, quarantine_frames_per_pass_cap: int = DEFAULT_PASS_CAP) -> None:
        self.cap: int = quarantine_frames_per_pass_cap
        self.dropped_implausible_count: int = 0
        self.undecoded_count: int = 0
        self.rr_bundles_rejected_count: int = 0
        self.quarantined_frames_in_pass: int = 0

        self.is_quarantined: bool = False
        self.quarantined_at: Optional[float] = None
        self.quarantine_reason: Optional[QuarantineReason] = None

    def record_undecoded_frame(
        self,
        reason: QuarantineReason = QuarantineReason.CORRUPT_FRAMES,
        timestamp: float = 0.0,
    ) -> bool:
        """Records an undecoded or corrupt frame.
        
        Engages ingest quarantine if the per-pass cap is reached.
        Returns whether quarantine is now holding.
        """
        self.undecoded_count += 1
        self.quarantined_frames_in_pass += 1

        if self.quarantined_frames_in_pass >= self.cap:
            self.is_quarantined = True
            self.quarantine_reason = reason
            self.quarantined_at = timestamp

        return self.is_quarantined

    def record_dropped_implausible(self) -> None:
        """Increments count of dropped implausible samples (e.g. out of range HR or future epoch)."""
        self.dropped_implausible_count += 1

    def record_rejected_rr_bundle(self) -> None:
        """Increments count of rejected R-R interval bundles."""
        self.rr_bundles_rejected_count += 1

    def note_pass_completed(self, valid_record_count: int) -> None:
        """Evaluates pass completion.
        
        If the pass decoded valid records with zero quarantined frames, clears
        the quarantine stamp ("Ingest quality recovered: this pass decoded normally").
        Resets per-pass counter for the next offload.
        """
        if valid_record_count > 0 and self.quarantined_frames_in_pass == 0:
            self.is_quarantined = False
            self.quarantine_reason = None
            self.quarantined_at = None

        self.quarantined_frames_in_pass = 0

    @property
    def should_refuse_backfill(self) -> bool:
        """True when ingest quarantine holds; historical backfill must be refused."""
        return self.is_quarantined
