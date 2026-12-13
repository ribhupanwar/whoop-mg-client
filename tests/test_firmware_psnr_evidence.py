import unittest

from tools.firmware_psnr_evidence import compare_paired_v18, parse_psnr


def message(a, b, state=2):
    return f"  123456: SIGPROC: pSNR A {a}, pSNR B {b}, hr_switching_state {state}\n"


def record(x, y):
    raw = bytearray(112)
    raw[:2] = b"\x2f\x12"
    raw[100:102] = bytes((x & 255, y & 255))
    return bytes(raw)


class FirmwarePSNRTests(unittest.TestCase):
    def test_signed_fields_and_unavailable(self):
        obs = parse_psnr(message(-128, 127, 255))
        self.assertEqual((obs.clock_raw, obs.a_raw, obs.b_raw, obs.switching_state_raw),
                         (123456, -128, 127, 255))
        self.assertIsNone(obs.a_available)
        self.assertEqual(obs.b_available, 127)

    def test_captured_console_prefix_shape(self):
        # Prefix shape observed in CRC-valid owner archive console lines.
        # The pSNR values here are synthetic, not a captured pSNR observation.
        obs = parse_psnr(" 54, 144754639: SIGPROC: pSNR A -17, pSNR B 33, hr_switching_state 2")
        self.assertEqual((obs.prefix_id_raw, obs.clock_raw, obs.a_raw, obs.b_raw),
                         (54, 144754639, -17, 33))
        self.assertIsNone(parse_psnr(message(1, 2)).prefix_id_raw)
        self.assertIsNone(parse_psnr("4294967296, " + message(1, 2).strip()))
        self.assertIsNone(parse_psnr("54, " + message(1, 2).replace("123456", "18446744073709551616").strip()))
        self.assertIsNone(parse_psnr("54, 123: BLE: pSNR A 1, pSNR B 2, hr_switching_state 0"))

    def test_scope_and_invalid_values(self):
        for bad in (message(-129, 0), message(0, 128), message(1, 2, 256),
                    message(1, 2).replace("123456", "18446744073709551616"),
                    "pSNR A 1, pSNR B 2", message(1, 2) + "extra"):
            self.assertIsNone(parse_psnr(bad))

    def test_distinct_orders(self):
        obs = parse_psnr(message(-17, 33))
        ab = compare_paired_v18(obs, record(-17, 33))
        ba = compare_paired_v18(obs, record(33, -17))
        self.assertEqual((ab.inner100_signed, ab.inner101_signed, ab.order_evidence),
                         (-17, 33, "a_then_b"))
        self.assertEqual(ba.order_evidence, "b_then_a")
        self.assertEqual(compare_paired_v18(obs, record(1, 2)).order_evidence, "mismatch")

    def test_equal_and_unavailable_not_counted_as_order_evidence(self):
        self.assertEqual(compare_paired_v18(parse_psnr(message(12, 12)), record(12, 12)).order_evidence,
                         "indistinguishable")
        self.assertEqual(compare_paired_v18(parse_psnr(message(-128, 12)), record(12, -128)).order_evidence,
                         "unavailable")
        self.assertEqual(compare_paired_v18(parse_psnr(message(12, 13)), record(12, -128)).order_evidence,
                         "unavailable")

    def test_other_layouts_rejected(self):
        obs = parse_psnr(message(1, 2))
        self.assertIsNone(compare_paired_v18(obs, record(1, 2)[:-1]))
        raw = bytearray(record(1, 2))
        raw[1] = 26
        self.assertIsNone(compare_paired_v18(obs, bytes(raw)))


if __name__ == "__main__":
    unittest.main()
