import unittest
from collections import Counter

from whoop.v18_spectral_fit_evidence import count_r28_candidate, count_v18_spectral_fit


class SpectralFitEvidenceTests(unittest.TestCase):
    def test_exhaustive_raw_state_code_and_flag_combinations(self):
        counts = Counter()
        for state in range(4):
            for code in range(256):
                for flag in range(2):
                    inner = bytearray(112)
                    inner[:2] = b"\x2f\x12"
                    inner[73] = 0xF3 | state << 2
                    inner[25] = 0xF7 | flag << 3
                    inner[97] = code
                    count_v18_spectral_fit(inner, counts)
        self.assertEqual(counts["spectral_fit_occurrences"], 2048)
        for state in range(4):
            self.assertEqual(counts[f"spectral_fit_state_{state}"], 512)
            for flag in range(2):
                self.assertEqual(counts[f"spectral_fit_state_{state}_b25_bit3_{flag}"], 256)
            for code in range(256):
                self.assertEqual(counts[f"spectral_fit_state_{state}_b97_code_{code}"], 2)
        self.assertEqual(counts["spectral_fit_state2_without_b25_bit3"], 256)
        self.assertEqual(counts["spectral_fit_b25_bit3_without_state2"], 768)

    def test_wrong_v18_shape_is_ignored(self):
        counts = Counter()
        for inner in (b"", b"\x2f\x12" + bytes(109), b"\x2b\x12" + bytes(110),
                      b"\x2f\x1c" + bytes(110)):
            count_v18_spectral_fit(inner, counts)
        self.assertFalse(counts)

    def test_r28_keeps_route_and_length_without_decoding(self):
        counts = Counter()
        for inner in (b"\x2f\x1c" + bytes(14), b"\x2f\x1c" + bytes(18),
                      b"\x2b\x1c" + bytes(14), b"\x31\x1c" + bytes(14),
                      b"\x2f\x1a" + bytes(14), b"\x2f\x1c\x00", b""):
            count_r28_candidate(inner, counts)
        self.assertEqual(counts, Counter({
            "r28_history_candidate_occurrences": 2,
            "r28_history_candidate_inner_len_16": 1,
            "r28_history_candidate_inner_len_20": 1,
            "r28_live_candidate_occurrences": 1,
            "r28_live_candidate_inner_len_16": 1,
        }))


if __name__ == "__main__":
    unittest.main()
