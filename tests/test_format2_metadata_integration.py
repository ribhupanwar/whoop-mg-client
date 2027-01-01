"""Cross-API regression coverage for format-2 quarantine and wire direction."""
import unittest

from whoop.crc import crc16_modbus
from whoop.framing import GEN4_PROFILE, FrameReassembler, build_frame
from tests.test_format2_quarantine import opaque_frame


def framed_direction(payload, marker):
    frame = bytearray(build_frame(payload))
    frame[4:6] = marker
    frame[6:8] = crc16_modbus(frame[:6]).to_bytes(2, "little")
    return bytes(frame)


class Format2MetadataIntegrationTests(unittest.TestCase):
    def test_every_split_preserves_only_real_format1_direction(self):
        nested = framed_direction(b"fake", b"\x01\x00")
        opaque = opaque_frame(b"\x40\x01\x00\x00" + nested)
        valid = framed_direction(b"real", b"\x01\x00") + build_frame(b"host")
        stream = opaque + valid
        for split in range(len(stream) + 1):
            with self.subTest(split=split):
                r = FrameReassembler()
                out = r.feed_with_metadata(stream[:split]) + r.feed_with_metadata(stream[split:])
                self.assertEqual([(x.inner, x.wire_direction) for x in out],
                                 [(b"real", "inbound"), (b"host", "outbound")])
                self.assertEqual(r.pending, 0)
                self.assertEqual(r.quarantined_format2_frames, 1)
                self.assertEqual(r.quarantined_format2_bytes, len(opaque))
                self.assertEqual(r.dropped_bytes, len(opaque))

    def test_timeout_shared_between_legacy_and_metadata_apis(self):
        opaque = opaque_frame(bytes(120))
        r = FrameReassembler()
        self.assertEqual(r.feed(opaque[:20], now=100), [])
        self.assertEqual(r.feed_with_metadata(b"", now=111.99), [])
        frames = r.feed_with_metadata(framed_direction(b"next", b"\x01\x00"), now=112)
        self.assertEqual([(x.inner, x.wire_direction) for x in frames], [(b"next", "inbound")])
        self.assertEqual(r.format2_partial_timeouts, 1)
        self.assertEqual(r.dropped_bytes, 20)
        self.assertEqual(r.quarantined_format2_frames, 0)
        self.assertEqual(r.feed(build_frame(b"host"), now=125), [b"host"])
        self.assertEqual(r.format2_partial_timeouts, 1)

    def test_gen4_and_unknown_direction_still_distinct(self):
        gen4 = FrameReassembler(GEN4_PROFILE).feed_with_metadata(build_frame(b"gen4", GEN4_PROFILE))
        self.assertEqual([(x.inner, x.direction_marker, x.wire_direction) for x in gen4],
                         [(b"gen4", None, "not_applicable")])
        unknown = FrameReassembler().feed_with_metadata(framed_direction(b"test", b"\x02\x03"))
        self.assertEqual([(x.inner, x.direction_marker, x.wire_direction) for x in unknown],
                         [(b"test", b"\x02\x03", "unknown")])


if __name__ == "__main__":
    unittest.main()
