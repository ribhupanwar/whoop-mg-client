import json
import unittest
from pathlib import Path

from whoop.accuracy.hr_selector_flags import (
    decode_inner24_from_auxiliary12,
    decode_inner24_hr_selector_flags,
)


class HRSelectorFlagsTests(unittest.TestCase):
    def test_decoder_parity_and_bounds(self):
        self.assertIsNone(decode_inner24_hr_selector_flags(None))
        self.assertIsNone(decode_inner24_hr_selector_flags(-1))
        self.assertIsNone(decode_inner24_hr_selector_flags(256))
        self.assertIsNone(decode_inner24_hr_selector_flags(True))
        self.assertIsNone(decode_inner24_from_auxiliary12(None))
        self.assertIsNone(decode_inner24_from_auxiliary12(b"\x80" * 11))

        d0 = decode_inner24_hr_selector_flags(0x00)
        self.assertFalse(d0.direct_seed_hr_fallback)
        self.assertFalse(d0.reference_cardiac_bit6)

        d7 = decode_inner24_from_auxiliary12(bytes([0x80]) + b"\x00" * 11)
        self.assertEqual(d7.byte24_raw, 0x80)
        self.assertTrue(d7.direct_seed_hr_fallback)
        self.assertFalse(d7.reference_cardiac_bit6)

        d67 = decode_inner24_hr_selector_flags(0xC0)
        self.assertTrue(d67.direct_seed_hr_fallback)
        self.assertTrue(d67.reference_cardiac_bit6)

    def test_v15_fixture_invariants(self):
        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "v15_inner24_bit7_fixtures.json"
        data = json.loads(path.read_text(encoding="utf-8"))
        self.assertFalse(data["binary_equivalence_assumed"])
        self.assertFalse(data["type40_is_clinical_reference"])

        full = data["by_sq_b5_b24_7"]
        self.assertEqual(sum(v["n"] for v in full.values()), data["total_aux_sq_rows"])
        self.assertNotIn("le_-5.2|b5=0|b24_7=1", full)
        self.assertNotIn("le_-5.2|b5=1|b24_7=1", full)
        self.assertEqual(data["b24_7_overall_census"]["sq_le_minus5_2_pct"], 0.0)

        # Inside (-5.2..-3.5, b5=0), b24_7=1 shows the stillness/fallback paradox:
        # higher RR coverage & lower RR jumps, yet 5.8x HR jumps and 3.21x Type-40 >=10 bpm error.
        c0 = full["-5.2..-3.5|b5=0|b24_7=0"]
        c1 = full["-5.2..-3.5|b5=0|b24_7=1"]
        self.assertGreater(c1["rr_cov_pct"], c0["rr_cov_pct"])
        self.assertLess(c1["rr_jump_gt250ms_pct"], c0["rr_jump_gt250ms_pct"])
        self.assertGreater(c1["hr_jump_ge5_pct"], c0["hr_jump_ge5_pct"] * 5.0)

        t40 = data["type40_by_sq_b5_b24_7"]
        self.assertEqual(sum(v["n"] for v in t40.values()), data["total_type40_matched"])
        t0 = t40["-5.2..-3.5|b5=0|b24_7=0"]
        t1 = t40["-5.2..-3.5|b5=0|b24_7=1"]
        self.assertGreater(t1["ge10_pct"], t0["ge10_pct"] * 3.0)
        self.assertGreater(t1["mae"], t0["mae"] * 2.0)

        # Negative control: b24_6 unstratified excess error disappears after stratification.
        b6 = data["type40_b24_6_simpsons_control"]
        self.assertGreater(b6["unstratified_on"]["ge10_pct"], b6["unstratified_off"]["ge10_pct"])
        self.assertLess(b6["le_-5.2|b5=0|b24_6=1"]["mae"], b6["le_-5.2|b5=0|b24_6=0"]["mae"])
        self.assertLess(b6["-5.2..-3.5|b5=0|b24_6=1"]["mae"], b6["-5.2..-3.5|b5=0|b24_6=0"]["mae"])

        # b24 bit 2 is 100% HR==0 in this cohort.
        self.assertEqual(data["b24_other_bits_census"]["bit2"]["hr0_pct"], 100.0)


if __name__ == "__main__":
    unittest.main()
