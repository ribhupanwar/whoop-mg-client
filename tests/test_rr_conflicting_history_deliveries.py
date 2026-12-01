"""Regression tests for conflicting historical RR re-deliveries (NOOP #1451).

A repeated source second can contain DIFFERENT RR words. Never concatenate
both deliveries into one physiological second. These tests deliberately
exercise the existing Python HRV path without changing protected algorithms.
"""

import unittest

from whoop.metrics import hrv
from whoop.records import RecordHeader, V18Sample


def record(second, rr, index=None):
    return V18Sample(
        header=RecordHeader(
            version=18, flags=0x80,
            record_index=second if index is None else index,
            unix=second, subsec_q15=0,
        ),
        heart_rate=60, rr_intervals_ms=list(rr), dynamic_accel_g=0.01,
    )


class ConflictingHistoryDeliveryTests(unittest.TestCase):
    def test_conflicting_values_same_second_do_not_double_beats(self):
        original = [record(t, (800, 810)) for t in range(100, 160)]
        redelivery = [
            record(t, (790, 820), index=10000 + t) for t in range(100, 160)
        ]
        baseline = hrv(original)
        replayed = hrv(original + redelivery)
        self.assertEqual(replayed.beats, baseline.beats)
        self.assertEqual(replayed.nn_beats, baseline.nn_beats)
        # Equal beat counts do not imply equal HRV when the competing RR\n        # values differ; this test asserts count integrity only.\n        self.assertIsNotNone(replayed.rmssd_ms)

    def test_better_quality_redelivery_replaces_bad_original(self):
        originals = [record(t, (800, 810)) for t in range(100, 160)]
        originals[15] = record(115, (800, 5000))
        replacement = record(115, (800, 810), index=900115)
        expected = hrv([replacement if x.unix == 115 else x for x in originals])
        actual = hrv(originals + [replacement])
        self.assertEqual(actual.beats, expected.beats)
        self.assertAlmostEqual(actual.rmssd_ms, expected.rmssd_ms)

    def test_nonoverlapping_delivery_adds_seconds_without_doubling(self):
        first = [record(t, (800, 810)) for t in range(100, 160)]
        second = [record(t, (800, 810), index=t + 9000)
                  for t in range(150, 180)]
        actual = hrv(first + second)
        expected = hrv([record(t, (800, 810)) for t in range(100, 180)])
        self.assertEqual(actual.beats, expected.beats)
        self.assertAlmostEqual(actual.rmssd_ms, expected.rmssd_ms)


if __name__ == "__main__":
    unittest.main()
