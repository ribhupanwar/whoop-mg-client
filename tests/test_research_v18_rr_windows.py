"""Research-only RR window gating tests."""
import unittest

from whoop.records import RecordHeader, V18Sample
from whoop.research_v18_rr_windows import analyze_v18_rr_windows


def row(second, rr=(800, 820), padding=True):
    return V18Sample(
        header=RecordHeader(version=18, flags=0x80, record_index=second,
                            unix=1800000000 + second, subsec_q15=0),
        heart_rate=74, rr_intervals_ms=list(rr), rr_padding_valid=padding,
        spo2_candidate_status="pct",
    )


class FiveMinuteRRWindowTests(unittest.TestCase):
    def test_complete_window_reports_candidate_not_whoop_hrv(self):
        rows = [row(i) for i in range(300)]
        result = analyze_v18_rr_windows(rows)[0]
        self.assertEqual(result.observed_seconds, 300)
        self.assertEqual(result.rr_count, 600)
        self.assertIsNone(result.rejection_reason)
        self.assertIsNotNone(result.rmssd_candidate_ms)
        self.assertEqual(result.spo2_candidate_seconds, 300)

    def test_short_window_has_no_candidate(self):
        result = analyze_v18_rr_windows([row(i) for i in range(20)])[0]
        self.assertEqual(result.rejection_reason, "insufficient_seconds_coverage")
        self.assertIsNone(result.rmssd_candidate_ms)

    def test_untrusted_padding_blocks_candidate(self):
        rows = [row(i, padding=(i != 100)) for i in range(300)]
        result = analyze_v18_rr_windows(rows)[0]
        self.assertEqual(result.rejection_reason, "rr_padding_untrusted")
        self.assertIsNone(result.rmssd_candidate_ms)

    def test_outlier_rr_is_filtered(self):
        rows = [row(i, rr=(800, 810)) for i in range(300)]
        rows[120] = row(120, rr=(200, 810))
        result = analyze_v18_rr_windows(rows)[0]
        self.assertIsNone(result.rejection_reason)
        self.assertIsNotNone(result.rmssd_candidate_ms)
        self.assertLess(result.rmssd_candidate_ms, 30)

    def test_missing_second_does_not_create_false_successive_pair(self):
        rows = [row(i, rr=(800, 800) if i < 150 else (1000, 1000)) for i in range(300) if i != 150]
        result = analyze_v18_rr_windows(rows)[0]
        self.assertIsNone(result.rejection_reason)
        self.assertAlmostEqual(result.rmssd_candidate_ms, 0.0)

    def test_duplicate_second_not_double_counted(self):
        rows = [row(i) for i in range(300)]
        rows.append(row(100))
        result = analyze_v18_rr_windows(rows)[0]
        self.assertEqual(result.duplicate_seconds, 1)
        self.assertEqual(result.rr_count, 600)


if __name__ == "__main__":
    unittest.main()
