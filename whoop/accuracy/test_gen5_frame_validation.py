import unittest
from whoop.accuracy.gen5_frame_validation import Frame, decode_frame, encode_frame, crc16_modbus


class Gen5FrameValidationTests(unittest.TestCase):
    def test_captured_client_hello_vector(self):
        # Public WHOOP 5/MG captured hello; checks full wire layout and both CRCs.
        raw = bytes.fromhex("AA 01 08 00 00 01 E6 71 23 01 91 01 36 3E 5C 8D")
        frame = decode_frame(raw)
        self.assertEqual(frame.field, 0x0100)
        self.assertEqual(frame.inner, bytes.fromhex("23 01 91 01"))
        self.assertEqual(encode_frame(frame), raw)

    def test_unaligned_payload_rejected(self):
        with self.assertRaisesRegex(ValueError, "aligned"):
            encode_frame(Frame(0x0100, bytes.fromhex("23 01 91")))

    def test_short_frame_rejected(self):
        with self.assertRaises(ValueError):
            decode_frame(bytes.fromhex("AA 01 04 00 00 01"))

    def test_crc16_standard_vector(self):
        self.assertEqual(crc16_modbus(b"123456789"), 0x4B37)

    def test_round_trip(self):
        frame = Frame(field=0x0100, inner=bytes.fromhex("23009101"))
        self.assertEqual(decode_frame(encode_frame(frame)), frame)

    def test_corrupted_header_rejected(self):
        raw = bytearray(encode_frame(Frame(0x0100, bytes.fromhex("23009101"))))
        raw[4] ^= 1
        with self.assertRaisesRegex(ValueError, "CRC16"):
            decode_frame(bytes(raw))

    def test_corrupted_payload_rejected(self):
        raw = bytearray(encode_frame(Frame(0x0100, bytes.fromhex("23009101"))))
        raw[9] ^= 1
        with self.assertRaisesRegex(ValueError, "CRC32"):
            decode_frame(bytes(raw))

    def test_length_rejected(self):
        raw = encode_frame(Frame(0x0100, bytes.fromhex("23009101")))
        with self.assertRaisesRegex(ValueError, "length"):
            decode_frame(raw + bytes((0,)))


if __name__ == "__main__":
    unittest.main()
