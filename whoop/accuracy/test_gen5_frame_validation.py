import unittest
from whoop.accuracy.gen5_frame_validation import Frame, decode_frame, encode_frame, crc16_modbus


class Gen5FrameValidationTests(unittest.TestCase):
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
