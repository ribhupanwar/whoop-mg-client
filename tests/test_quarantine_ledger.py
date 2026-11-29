"""Deterministic unit tests for IngestQuarantineLedger."""

import unittest
from whoop.quarantine_ledger import IngestQuarantineLedger, QuarantineReason


class TestIngestQuarantineLedger(unittest.TestCase):
    def setUp(self) -> None:
        self.ledger = IngestQuarantineLedger(quarantine_frames_per_pass_cap=5)

    def test_initial_state_healthy(self) -> None:
        self.assertFalse(self.ledger.is_quarantined)
        self.assertFalse(self.ledger.should_refuse_backfill)
        self.assertIsNone(self.ledger.quarantine_reason)
        self.assertEqual(self.ledger.undecoded_count, 0)
        self.assertEqual(self.ledger.dropped_implausible_count, 0)
        self.assertEqual(self.ledger.rr_bundles_rejected_count, 0)

    def test_cap_engages_quarantine(self) -> None:
        for i in range(4):
            quarantined = self.ledger.record_undecoded_frame(
                reason=QuarantineReason.TRUNCATED_PAYLOAD, timestamp=1_700_000_000 + i
            )
            self.assertFalse(quarantined)

        # 5th frame reaches cap
        quarantined = self.ledger.record_undecoded_frame(
            reason=QuarantineReason.CORRUPT_FRAMES, timestamp=1_700_000_005
        )
        self.assertTrue(quarantined)
        self.assertTrue(self.ledger.is_quarantined)
        self.assertTrue(self.ledger.should_refuse_backfill)
        self.assertEqual(self.ledger.quarantine_reason, QuarantineReason.CORRUPT_FRAMES)
        self.assertEqual(self.ledger.quarantined_at, 1_700_000_005)
        self.assertEqual(self.ledger.undecoded_count, 5)

    def test_clean_pass_recovers_quarantine(self) -> None:
        # Put ledger in quarantine
        for _ in range(5):
            self.ledger.record_undecoded_frame(reason=QuarantineReason.CORRUPT_FRAMES)
        self.assertTrue(self.ledger.is_quarantined)

        # Finish that corrupt pass
        self.ledger.note_pass_completed(valid_record_count=0)
        # Quarantine still holds across pass boundary until a successful pass
        self.assertTrue(self.ledger.is_quarantined)

        # Next pass decodes 100 valid records with zero errors
        self.ledger.note_pass_completed(valid_record_count=100)
        self.assertFalse(self.ledger.is_quarantined)
        self.assertFalse(self.ledger.should_refuse_backfill)
        self.assertIsNone(self.ledger.quarantine_reason)
        self.assertIsNone(self.ledger.quarantined_at)

    def test_auxiliary_counters(self) -> None:
        self.ledger.record_dropped_implausible()
        self.ledger.record_dropped_implausible()
        self.ledger.record_rejected_rr_bundle()

        self.assertEqual(self.ledger.dropped_implausible_count, 2)
        self.assertEqual(self.ledger.rr_bundles_rejected_count, 1)


if __name__ == "__main__":
    unittest.main()
