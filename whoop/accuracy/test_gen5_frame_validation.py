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

    def test_maximum_aligned_format1_envelope_round_trip(self):
        # Swift Gen5Frame.isValidDeclaredLength limits the complete envelope
        # to 65,535 bytes. The largest word-aligned envelope is 65,532.
        frame = Frame(0x0100, bytes(65_520))
        raw = encode_frame(frame)
        self.assertEqual(len(raw), 65_532)
        self.assertEqual(decode_frame(raw), frame)

    def test_oversized_format1_encoder_rejected(self):
        for size in (65_524, 65_528):
            with self.subTest(payload_size=size):
                with self.assertRaises(ValueError):
                    encode_frame(Frame(0x0100, bytes(size)))

    def test_oversized_crc_valid_format1_decoder_rejected(self):
        import binascii
        # Independent wire fixture: the u16 declared length fits, but the
        # complete frame exceeds the production Swift parser's bound.
        for size in (65_524, 65_528):
            with self.subTest(payload_size=size):
                inner = bytes(size)
                prefix = b"\xaa\x01" + (size + 4).to_bytes(2, "little") + b"\x00\x01"
                raw = (prefix + crc16_modbus(prefix).to_bytes(2, "little")
                       + inner + binascii.crc32(inner).to_bytes(4, "little"))
                with self.assertRaises(ValueError):
                    decode_frame(raw)


class Format2EnvelopeObservationTests(unittest.TestCase):
    @staticmethod
    def candidate(body=b"\x40\x01\x00\x00", field=1):
        # Synthetic layout fixture, not a captured or approved format-2 packet.
        import binascii
        from whoop.accuracy.gen5_frame_validation import crc16_modbus
        prefix = (b"\xaa\x02" + (len(body) + 4).to_bytes(2, "little")
                  + field.to_bytes(2, "little"))
        return (prefix + crc16_modbus(prefix).to_bytes(2, "little") + body
                + binascii.crc32(body).to_bytes(4, "little"))

    def test_structural_observation_does_not_accept_or_expose_payload(self):
        from whoop.accuracy.gen5_frame_validation import inspect_format2_envelope
        raw = self.candidate()
        observation = inspect_format2_envelope(raw)
        self.assertEqual(observation.field, 1)
        self.assertEqual(observation.declared_length, 8)
        self.assertEqual(observation.padded_body_length, 4)
        self.assertTrue(observation.header_crc_matches_format1)
        self.assertTrue(observation.body_crc_matches_format1)
        self.assertFalse(hasattr(observation, "inner"))
        with self.assertRaises(ValueError):
            decode_frame(raw)

    def test_checksum_comparisons_are_independent(self):
        from whoop.accuracy.gen5_frame_validation import inspect_format2_envelope
        raw = bytearray(self.candidate())
        raw[6] ^= 1
        observation = inspect_format2_envelope(bytes(raw))
        self.assertFalse(observation.header_crc_matches_format1)
        self.assertTrue(observation.body_crc_matches_format1)
        raw = bytearray(self.candidate())
        raw[-1] ^= 1
        observation = inspect_format2_envelope(bytes(raw))
        self.assertTrue(observation.header_crc_matches_format1)
        self.assertFalse(observation.body_crc_matches_format1)

    def test_structural_bounds(self):
        from whoop.accuracy.gen5_frame_validation import inspect_format2_envelope
        raw = self.candidate()
        for bad in (raw[:-1], raw + b"\0", b"\xaa\x01" + raw[2:],
                    self.candidate(b"123"), self.candidate(b"x" * 65_524),
                    b"\xaa\x02"):
            with self.subTest(length=len(bad)):
                with self.assertRaises(ValueError):
                    inspect_format2_envelope(bad)

    def test_empty_body_is_structural_only(self):
        from whoop.accuracy.gen5_frame_validation import inspect_format2_envelope
        raw = self.candidate(b"")
        self.assertEqual(inspect_format2_envelope(raw).padded_body_length, 0)
        with self.assertRaises(ValueError):
            decode_frame(raw)


if __name__ == "__main__":
    unittest.main()

