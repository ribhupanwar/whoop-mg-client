"""Deterministic cross-decoder tests for the WHOOP 5 v26 optical waveform.

Compares the canonical full wire and its exact inner payload, including CRC,
metadata and reconstructed sample parity. Synthetic continuity is separate.
"""

import unittest

from whoop.records import V26_SAMPLE_COUNT, decode_v26
from whoop.research_v26_cross_decoder import (
    build_inner_v26,
    continuity_ratio,
    cross_decode,
    encode_records,
    synthetic_ppg_seconds,
    _autocorr_peak_bpm,
)
from whoop.framing import build_frame
from whoop.research_noop_v26 import parse_v26_wire
from tests.test_records import REAL_V26


class CrossDecoderEquivalenceTests(unittest.TestCase):
    def test_real_capture_inner_and_reframed_wire_have_same_25_samples(self):
        # The retained fixture contains an inner payload. Reframing it is
        # a constructed CRC wrapper, not a second independent capture.
        wire = build_frame(REAL_V26)
        parsed = parse_v26_wire(wire)
        self.assertIsNotNone(parsed)
        self.assertEqual(len(parsed.deltas), 24)
        self.assertEqual(len(parsed.samples), 25)
        result = cross_decode(REAL_V26, wire)
        self.assertIsNotNone(result)
        self.assertTrue(result.raw_deltas_match)
        self.assertTrue(result.reconstruction_matches)
        self.assertTrue(result.metadata_matches)
        self.assertTrue(result.ambiguity_matches)
        self.assertEqual(result.strap_sample_count, V26_SAMPLE_COUNT)
        self.assertEqual(result.strap_sample_count, result.wire_sample_count)

    def test_different_payload_and_invalid_crc_do_not_establish_parity(self):
        changed = bytearray(REAL_V26)
        changed[13] ^= 1
        self.assertIsNone(cross_decode(REAL_V26, build_frame(bytes(changed))))
        broken = bytearray(build_frame(REAL_V26))
        broken[-1] ^= 1
        self.assertIsNone(cross_decode(REAL_V26, bytes(broken)))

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