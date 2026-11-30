"""Research-only tests for the WHOOP MG R17 filtered-ECG diagnostics.

Fixtures are synthetic, built from the OpenStrap-verified R17 layout. No real
paired capture exists in this workspace, so these tests validate the decoder and
the *internal* candidate relationship, not physiological correctness.
"""

import math
import unittest

from whoop.research_r17_ecg import (
    MAX_SAMPLES,
    PACKET_TYPE_HISTORICAL,
    PACKET_TYPE_REALTIME_RAW,
    VARIABILITY_UNAVAILABLE,
    build_r17_inner,
    parse_r17,
    rms_successive_difference,
    rmssd_of_rr,
    variability_candidate,
)


class R17LayoutTests(unittest.TestCase):
    def test_named_fields_read_at_verified_offsets(self):
        inner = build_r17_inner(
            samples=[5] * 100,
            sequence=23940969,
            strap_seconds=1787823784,
            subseconds=12345,
            quality=3,
            flags=0x0C,
            result=1,
            s2_state=2,
            progress=100,
            unreadable=0,
            average_hr=77,
            live_hr=78,
            variability=29,
        )
        p = parse_r17(inner)
        self.assertIsNotNone(p)
        self.assertEqual(p.packet_type, PACKET_TYPE_REALTIME_RAW)
        self.assertTrue(p.is_live)
        self.assertEqual(p.sequence, 23940969)
        self.assertEqual(p.strap_seconds, 1787823784)
        self.assertEqual(p.subseconds, 12345)
        self.assertAlmostEqual(p.strap_time, 1787823784 + 12345 / 32768.0, places=9)
        self.assertEqual(p.status.quality, 3)
        self.assertEqual(p.status.flags_raw, 0x0C)
        self.assertEqual(p.status.result, 1)
        self.assertEqual(p.status.s2_state, 2)
        self.assertEqual(p.status.progress, 100)
        self.assertTrue(p.status.is_terminal)
        self.assertEqual(p.status.average_hr, 77)
        self.assertEqual(p.status.live_hr, 78)
        self.assertEqual(p.status.variability_raw, 29)
        self.assertEqual(p.sample_count, 100)
        self.assertEqual(len(p.samples), 100)

    def test_type47_is_stored_and_requires_allow(self):
        inner = build_r17_inner(samples=[1, 2], packet_type=PACKET_TYPE_HISTORICAL)
        self.assertIsNone(parse_r17(inner))
        p = parse_r17(inner, allow_stored=True)
        self.assertIsNotNone(p)
        self.assertFalse(p.is_live)

    def test_wrong_revision_rejected(self):
        inner = bytearray(build_r17_inner(samples=[1, 2]))
        inner[1] = 16
        self.assertIsNone(parse_r17(bytes(inner)))

    def test_count_above_capacity_rejected(self):
        inner = bytearray(build_r17_inner(samples=[0] * MAX_SAMPLES))
        inner[24:26] = (MAX_SAMPLES + 1).to_bytes(2, "little")
        self.assertIsNone(parse_r17(bytes(inner)))

    def test_truncated_sample_block_rejected(self):
        # 99 samples of room, but the declared count says 100.
        inner = bytearray(build_r17_inner(samples=[0] * 99, total_len=26 + 2 * 99))
        inner[24:26] = (100).to_bytes(2, "little")
        self.assertIsNone(parse_r17(bytes(inner)))

    def test_tail_preserved_byte_exact(self):
        inner = bytearray(build_r17_inner(samples=[7] * 49))
        for i in range(26 + 98, 228):
            inner[i] = (i * 31) & 0xFF
        p = parse_r17(bytes(inner))
        self.assertEqual(len(p.tail), 104)
        self.assertEqual(p.tail, bytes(inner[124:]))

    def test_signed_samples_no_rescale(self):
        p = parse_r17(build_r17_inner(samples=[-1, 1, 0x7FFF, -32768]))
        self.assertEqual(p.samples, (-1, 1, 32767, -32768))


class R17VariabilityTests(unittest.TestCase):
    def test_sentinel_is_unavailable_not_zero(self):
        unavailable = parse_r17(build_r17_inner(samples=[1], variability=VARIABILITY_UNAVAILABLE))
        self.assertIsNone(unavailable.status.variability_raw)
        zero = parse_r17(build_r17_inner(samples=[1], variability=0))
        self.assertEqual(zero.status.variability_raw, 0)

    def test_unreadable_reasons_named_in_bit_order(self):
        p = parse_r17(build_r17_inner(samples=[1], unreadable=0x0F))
        self.assertEqual(
            p.status.unreadable_reasons,
            ["low_amplitude", "significant_noise", "unstable_signal", "not_enough_data"],
        )
        p2 = parse_r17(build_r17_inner(samples=[1], unreadable=0x10))
        self.assertEqual(p2.status.unreadable_reasons, ["unknown_bits_0x10"])

    def test_candidate_matches_documented_two_times_rms_successive_difference(self):
        # 30 samples whose successive-difference RMS is exactly 10 -> candidate 20.
        samples = [0, 10] * 15  # differences are +-10, RMS = 10
        inner = build_r17_inner(samples=samples, variability=20)
        p = parse_r17(inner)
        cand = variability_candidate(p)
        self.assertAlmostEqual(cand.candidate_value, 20.0, places=6)
        self.assertTrue(cand.matches)

    def test_partial_callback_window_abstains(self):
        p = parse_r17(build_r17_inner(samples=[0, 10], variability=20))
        result = variability_candidate(p)
        self.assertIsNone(result.candidate_value)
        self.assertFalse(result.matches)

    def test_candidate_mismatch_is_reported_not_forced(self):
        inner = build_r17_inner(samples=[0, 10] * 15, variability=999)
        cand = variability_candidate(parse_r17(inner))
        self.assertFalse(cand.matches)
        self.assertIn("unresolved", cand.note)


class IndependentRmssdTests(unittest.TestCase):
    def test_rms_successive_difference_flatline_is_zero(self):
        self.assertEqual(rms_successive_difference([5] * 30), 0.0)

    def test_rms_successive_difference_needs_two_samples(self):
        self.assertIsNone(rms_successive_difference([5]))

    def test_rmssd_of_rr_standard_definition(self):
        # RR 1000,1010,1000 -> successive diffs +10,-10 -> RMSSD = 10.
        self.assertAlmostEqual(rmssd_of_rr([1000, 1010, 1000]), 10.0, places=6)
        self.assertIsNone(rmssd_of_rr([1000]))

    def test_shuffling_changes_successive_difference_negative_control(self):
        ordered = list(range(0, 200, 5))
        shuffled = ordered[:]
        shuffled = shuffled[::2] + shuffled[1::2]
        self.assertNotAlmostEqual(
            rms_successive_difference(ordered), rms_successive_difference(shuffled)
        )


if __name__ == "__main__":
    unittest.main()