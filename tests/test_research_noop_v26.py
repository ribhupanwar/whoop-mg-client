import struct
import unittest

from whoop.framing import build_frame
from whoop.research_noop_v26 import parse_v26_wire


class V26WireEvidenceTests(unittest.TestCase):
    def inner(self, burst=0xface, anchor=0x000ffff0, rail=False):
        b = bytearray(76)
        b[:3] = b"\x2f\x1a\x80"
        struct.pack_into("<IIH", b, 3, 0x01024107, 1_780_000_000, 123)
        struct.pack_into("<HI", b, 13, burst, anchor)
        deltas = list(range(-12, 12))
        if rail:
            deltas[3] = -32768
        struct.pack_into("<24h", b, 19, *deltas)
        struct.pack_into("<IHBBB", b, 67, 0x3c23d70a, 0x0bb0, 0x21, 1, 0)
        return bytes(b)

    def test_exact_wire_offsets_and_absolute_reconstruction(self):
        inner = self.inner()
        parsed = parse_v26_wire(build_frame(inner))
        self.assertIsNotNone(parsed)
        self.assertEqual(parsed.inner, inner)
        self.assertEqual(parsed.record_index, 0x01024107)
        self.assertEqual(parsed.burst_counter, 0xface)
        self.assertEqual(parsed.subsecond_raw, 123)
        self.assertEqual(parsed.anchor, -16)
        self.assertEqual(parsed.deltas, tuple(range(-12, 12)))
        self.assertEqual(parsed.samples[1], -28)
        self.assertEqual(len(parsed.samples), 25)
        self.assertEqual(parsed.motion_bits, 0x3c23d70a)
        self.assertEqual(parsed.optical_status_raw, 0x0bb0)
        self.assertEqual(parsed.band_state_raw, 0x21)

    def test_wrap_sign_extension_and_rail_ambiguity(self):
        for burst in (0, 65535):
            parsed = parse_v26_wire(build_frame(self.inner(burst, 0xfffffff0, True)))
            self.assertEqual(parsed.burst_counter, burst)
            self.assertEqual(parsed.anchor, -16)
            self.assertEqual(parsed.first_ambiguous_index, 4)
            self.assertEqual(len(parsed.samples), 4)
            self.assertEqual(len(parsed.deltas), 24)

    def test_independently_rejects_bad_crc_length_route_and_anchor(self):
        wire = build_frame(self.inner())
        for i in (6, 29, 87):
            broken = bytearray(wire)
            broken[i] ^= 1
            self.assertIsNone(parse_v26_wire(bytes(broken)))
        self.assertIsNone(parse_v26_wire(wire[:-1]))
        self.assertIsNone(parse_v26_wire(build_frame(self.inner(anchor=0x12300000))))
        for packet_type, revision in ((0x2b, 26), (0x2f, 21)):
            inner = bytearray(self.inner())
            inner[:2] = bytes((packet_type, revision))
            self.assertIsNone(parse_v26_wire(build_frame(bytes(inner))))


if __name__ == "__main__":
    unittest.main()
