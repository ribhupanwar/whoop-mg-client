"""Deterministic cross-decoder tests for the WHOOP 5 v26 optical waveform.

Grounds the 24-vs-25 sample question in identical raw frames and adds the
shuffled-record negative control requested by STRAP Phase 3 P0.3.
"""

import unittest

from whoop.records import V26_SAMPLE_COUNT, decode_v26
from whoop.research_v26_cross_decoder import (
    build_inner_v26,
    build_noop_wire,
    continuity_ratio,
    cross_decode,
    encode_records,
    synthetic_ppg_seconds,
    _autocorr_peak_bpm,
)
from whoop.research_noop_v26 import parse_noop_v26_frame
from tests.test_records import REAL_V26


class CrossDecoderEquivalenceTests(unittest.TestCase):
    def test_real_capture_25_vs_24_is_the_anchor(self):
        strap = decode_v26(REAL_V26)
        self.assertIsNotNone(strap)
        self.assertEqual(len(strap.samples), V26_SAMPLE_COUNT)  # 25

        # Re-encode the same 24 deltas into the NOOP wire layout.
        deltas = [strap.samples[i + 1] - strap.samples[i] for i in range(V26_SAMPLE_COUNT - 1)]
        wire = build_noop_wire(deltas, unix=strap.header.unix, channel=13, counter=7)
        noop = parse_noop_v26_frame(wire, crc_validated=True)
        self.assertIsNotNone(noop)
        self.assertEqual(len(noop.samples_raw), 24)  # 24, no anchor

        result = cross_decode(REAL_V26, wire)
        self.assertIsNotNone(result)
        self.assertTrue(result.deltas_match)
        self.assertTrue(result.reconstruction_matches_noop_plus_anchor)
        self.assertEqual(result.strap_sample_count, result.noop_sample_count + 1)

    def test_round_trip_inner_builder_matches_real_anchor_and_deltas(self):
        strap = decode_v26(REAL_V26)
        rebuilt = build_inner_v26(
            strap.samples, unix=strap.header.unix, record_index=strap.header.record_index
        )
        again = decode_v26(rebuilt)
        self.assertEqual(again.samples, strap.samples)

    def test_negative_anchor_sign_extends_identically_in_both(self):
        samples = [-16] + [0] * 24
        inner = build_inner_v26(samples, unix=1_780_000_000, record_index=0)
        self.assertEqual(decode_v26(inner).samples[0], -16)


class ContinuityAndPeakTests(unittest.TestCase):
    def test_ordered_records_are_continuous(self):
        records = synthetic_ppg_seconds(8)
        frames = encode_records(records)
        samples = []
        for f in frames:
            samples.extend(decode_v26(f).samples)
        ratio = continuity_ratio(samples)
        self.assertIsNotNone(ratio)
        # Ordered seams are no rougher than the within-record motion.
        self.assertLess(ratio, 1.0)

    def test_peak_interval_recovers_synthetic_hr(self):
        records = synthetic_ppg_seconds(8, hr_bpm=75.0, resp_bpm=15.0)
        samples = []
        for f in encode_records(records):
            samples.extend(decode_v26(f).samples)
        bpm = _autocorr_peak_bpm([float(s) for s in samples], 25)
        self.assertIsNotNone(bpm)
        self.assertAlmostEqual(bpm, 75.0, delta=6.0)

    def test_shuffled_records_fail_continuity_negative_control(self):
        records = synthetic_ppg_seconds(8)
        order = [7, 1, 4, 0, 6, 2, 5, 3]
        shuffled = [records[i] for i in order]
        samples = []
        for f in encode_records(shuffled):
            samples.extend(decode_v26(f).samples)
        ratio = continuity_ratio(samples)
        self.assertIsNotNone(ratio)
        # Shuffling creates large record-boundary jumps (>> ordered ratio ~0.8).
        self.assertGreater(ratio, 2.0)


if __name__ == "__main__":
    unittest.main()