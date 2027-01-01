import math
import struct
import unittest

from tools.firmware_v18_wire_evidence import (
    FIRMWARE_SHA256, SPO2_INTERCEPT_REFERENCE, SPO2_SLOPE_REFERENCE,
    inspect_spo2_ratio_math, inspect_v18_writer,
)


def inspect(raw, sha=FIRMWARE_SHA256):
    return inspect_v18_writer(bytes(raw), reference_image_sha256=sha)


def fixture():
    raw = bytearray(112)
    raw[:2] = b"\x2f\x12"
    struct.pack_into("<II", raw, 24, 0x40000140, 0x11223344)
    struct.pack_into("<f", raw, 33, 0.5)
    raw[56] = 0x10
    raw[73:75] = bytes((0x21, 98))
    raw[97:102] = bytes((255, 180, 182, 128, 35))
    return raw


class FirmwareV18WireEvidenceTests(unittest.TestCase):
    def test_exact_status_and_reversed_optical_pair_offsets(self):
        raw = fixture()
        obs = inspect(raw)
        self.assertEqual(obs.status_word_raw, 0x40000140)
        self.assertEqual(obs.second_status_word_raw, 0x11223344)
        self.assertEqual(obs.motion_word_bits, 0x3F000000)
        self.assertEqual(obs.counter_override_byte_raw, 0x10)
        self.assertEqual(obs.signal_byte_raw, 255)
        self.assertEqual((obs.quantized_optical_b_raw, obs.quantized_optical_a_raw), (180, 182))
        self.assertEqual((obs.psnr_b_raw, obs.psnr_a_raw), (-128, 35))
        self.assertIsNone(obs.psnr_b_available)
        self.assertEqual(obs.psnr_a_available, 35)
        self.assertEqual(obs.raw_inner, bytes(raw))

    def test_state_mismatch_is_preserved_not_rejected(self):
        raw = fixture()
        obs = inspect(raw)
        self.assertEqual(obs.internal_sleepflag_raw, 2)
        self.assertEqual(obs.packed_sleepflag_raw, 2)
        self.assertTrue(obs.sleepflag_matches)
        self.assertTrue(obs.contact_bit_matches)
        raw[73] = 0x30
        obs = inspect(raw)
        self.assertEqual(obs.packed_sleepflag_raw, 3)
        self.assertFalse(obs.sleepflag_matches)
        self.assertFalse(obs.contact_bit_matches)

    def test_spo2_fallback_and_status_codes(self):
        raw = fixture()
        for code, kind in ((0, "absent_or_default"), (1, "below_range"),
                           (2, "above_100_to_103"), (3, "at_least_104"),
                           (98, "estimate_or_zero_baseline_fallback"),
                           (93, "band_estimate_code"), (100, "band_estimate_code"),
                           (128, "diagnostic_flags"), (0xBC, "diagnostic_flags"),
                           (64, "opaque"), (255, "opaque")):
            raw[74] = code
            self.assertEqual(inspect(raw).spo2.kind, kind)
            self.assertEqual(inspect(raw).spo2.raw, code)
        raw[74] = 0xBC
        self.assertEqual(inspect(raw).spo2.flags_raw, (4, 8, 16, 32, 128))

    def test_spo2_arithmetic_reference_is_not_a_rounded_wire_code(self):
        self.assertEqual(struct.pack("<f", SPO2_INTERCEPT_REFERENCE).hex(), "094add42")
        self.assertEqual(struct.pack("<f", SPO2_SLOPE_REFERENCE).hex(), "2d329741")
        self.assertAlmostEqual(inspect_spo2_ratio_math(1, reference_image_sha256=FIRMWARE_SHA256),
                               91.7451000213623)
        for invalid in (math.nan, math.inf, -1, 1e308, True, "1", 10**1000):
            self.assertIsNone(inspect_spo2_ratio_math(invalid, reference_image_sha256=FIRMWARE_SHA256))
        self.assertIsNone(inspect_spo2_ratio_math(1, reference_image_sha256="wrong"))

    def test_exact_opt_in_scope(self):
        raw = fixture()
        self.assertIsNone(inspect(raw, "wrong"))
        self.assertIsNone(inspect(raw[:-1]))
        raw[1] = 26
        self.assertIsNone(inspect(raw))
        raw[1] = 18
        raw[0] = 43
        self.assertIsNone(inspect(raw))


if __name__ == "__main__":
    unittest.main()
