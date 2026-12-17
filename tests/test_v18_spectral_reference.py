import unittest
from collections import Counter

from whoop.v18_spectral_reference import count_v18_spectral_source, inspect_v18_spectral_source


def inner(code, *, psnr=(128, 128), oxygen=0, declared=0, rr=0):
    data = bytearray(112)
    data[:2] = b"\x2f\x12"
    data[97] = code
    data[100:102] = bytes(psnr)
    data[74] = oxygen
    data[15] = declared
    data[16:18] = rr.to_bytes(2, "little")
    return bytes(data)


class SpectralReferenceTests(unittest.TestCase):
    def test_every_code_retains_raw_value_and_reference_bounds(self):
        counts = Counter()
        for raw in range(256):
            payload = inner(raw)
            code = inspect_v18_spectral_source(payload)
            self.assertEqual(code.raw, raw)
            expected = "zero" if raw == 0 else "ceiling" if raw == 255 else "interior"
            self.assertEqual(code.classification, expected)
            self.assertEqual(code.reference_word_bounds, (raw, 0xFFFFFFFF if raw == 255 else raw))
            count_v18_spectral_source(payload, counts)
            self.assertEqual(counts[f"b97_code_{raw}_trials"], 1)
        self.assertEqual(counts["b97_reference_occurrences"], 256)
        self.assertEqual(counts["b97_reference_zero_trials"], 1)
        self.assertEqual(counts["b97_reference_interior_trials"], 254)
        self.assertEqual(counts["b97_reference_ceiling_trials"], 1)

    def test_endpoint_and_code_groups_keep_counterexamples(self):
        counts = Counter()
        payloads = [inner(0, psnr=(1, 2), declared=1, rr=800),
                    inner(33), inner(33, psnr=(1, 2), oxygen=95, declared=1, rr=700),
                    inner(255, psnr=(128, 2), declared=5, rr=800)]
        for payload in payloads:
            count_v18_spectral_source(payload, counts)
        self.assertEqual(counts["b97_reference_interior_trials"], 2)
        self.assertEqual(counts["b97_code_33_both_psnr_80"], 1)
        self.assertEqual(counts["b97_code_33_neither_psnr_80"], 1)
        self.assertEqual(counts["b97_code_33_b74_in_70_100"], 1)
        self.assertEqual(counts["b97_code_33_positive_declared_rr"], 1)
        self.assertEqual(counts["b97_reference_ceiling_trials"], 1)
        self.assertEqual(counts["b97_reference_ceiling_both_psnr_80"], 0)
        self.assertEqual(counts["b97_reference_ceiling_neither_psnr_80"], 0)
        self.assertEqual(counts["b97_reference_ceiling_positive_declared_rr"], 0)

    def test_invalid_route_or_length_does_not_create_evidence(self):
        good = inner(33)
        counts = Counter()
        for payload in (b"", good[:-1], good + b"\x00", b"\x2b" + good[1:],
                        b"\x2f\x1c" + good[2:]):
            self.assertIsNone(inspect_v18_spectral_source(payload))
            count_v18_spectral_source(payload, counts)
        self.assertFalse(counts)


if __name__ == "__main__":
    unittest.main()
