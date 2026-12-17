"""R17 empty-waveform evidence guards; no invented HRV values."""
import unittest

from whoop.research_r17_ecg import build_r17_inner, parse_r17, r17_ecg_quality


class R17EmptySignalTests(unittest.TestCase):
    def test_real_capture_shape_zero_samples_is_not_ecg(self):
        packet = parse_r17(build_r17_inner(samples=[], quality=0, flags=0,
            progress=0, live_hr=0, variability=0))
        self.assertIsNotNone(packet)
        result = r17_ecg_quality(packet)
        self.assertEqual(result["reason"], "no_ecg_samples")
        self.assertFalse(result["has_usable_waveform_candidate"])
        self.assertIsNone(result["hrv_rmssd_ms"])
        self.assertEqual(result["native_variability_raw"], 0)
        self.assertFalse(result["native_variability_unit_verified"])

    def test_all_zero_samples_are_not_usable(self):
        packet = parse_r17(build_r17_inner(samples=[0] * 30))
        self.assertEqual(r17_ecg_quality(packet)["reason"], "flatline_ecg_samples")

    def test_nonzero_constant_or_single_sample_is_not_usable(self):
        for samples in ([123]*30, [-123]*30, [123]):
            with self.subTest(samples=samples):
                packet = parse_r17(build_r17_inner(samples=samples))
                result = r17_ecg_quality(packet)
                self.assertEqual(result["reason"], "flatline_ecg_samples")
                self.assertFalse(result["has_usable_waveform_candidate"])
                self.assertEqual(packet.samples, tuple(samples))

    def test_nonzero_samples_only_candidate(self):
        packet = parse_r17(build_r17_inner(samples=[1, 2, 3, 4]))
        result = r17_ecg_quality(packet)
        self.assertTrue(result["has_usable_waveform_candidate"])
        self.assertIsNone(result["hrv_rmssd_ms"])

    def test_invalid_progress_rejected(self):
        packet = parse_r17(build_r17_inner(samples=[1, 2], progress=255))
        self.assertEqual(r17_ecg_quality(packet)["reason"], "invalid_ecg_status")


if __name__ == "__main__":
    unittest.main()
