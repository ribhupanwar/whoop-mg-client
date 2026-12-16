"""Hardware-free Python/native parity for opaque inbound AA02 envelopes."""
import unittest

from whoop.crc import crc16_modbus
from whoop.framing import GEN4_PROFILE, GEN5_PROFILE, FrameReassembler, build_frame, parse_frame


def opaque_frame(payload, *, inbound=True, version=2):
    frame = bytearray(build_frame(payload))
    frame[1] = version
    if inbound:
        frame[4:6] = b"\x01\x00"
    frame[6:8] = crc16_modbus(frame[:6]).to_bytes(2, "little")
    return bytes(frame)


class TestFormat2Quarantine(unittest.TestCase):
    def test_every_fragmentation_boundary_never_emits_nested_format1(self):
        nested = build_frame(b"\x2f\x12\x00\x01")
        opaque = opaque_frame(b"\x40\x01\x00\x00" + nested)
        self.assertIsNone(parse_frame(opaque))
        stream = opaque + build_frame(b"next")
        for split in range(len(stream) + 1):
            with self.subTest(split=split):
                r = FrameReassembler()
                result = r.feed(stream[:split]) + r.feed(stream[split:])
                self.assertEqual(result, [b"next"])
                self.assertEqual(r.pending, 0)
                self.assertEqual(r.dropped_bytes, len(opaque))
                self.assertEqual(r.bad_frames, 1)
                self.assertEqual(r.unsupported_format_headers, 1)
                self.assertEqual(r.quarantined_format2_frames, 1)
                self.assertEqual(r.quarantined_format2_bytes, len(opaque))

    def test_bytewise_and_consecutive_envelopes(self):
        opaque = opaque_frame(b"\x40\x01\x00\x00")
        stream = opaque + opaque + build_frame(b"next")
        r = FrameReassembler()
        out = []
        for byte in stream:
            out.extend(r.feed(bytes([byte])))
        self.assertEqual(out, [b"next"])
        self.assertEqual(r.quarantined_format2_frames, 2)
        self.assertEqual(r.quarantined_format2_bytes, 2 * len(opaque))

    def test_corrupt_crc_resyncs_without_quarantine(self):
        for index in (6, -1):
            with self.subTest(index=index):
                broken = bytearray(opaque_frame(b"\x40\x01\x00\x00"))
                broken[index] ^= 1
                r = FrameReassembler()
                self.assertEqual(r.feed(bytes(broken) + build_frame(b"next")), [b"next"])
                self.assertEqual(r.pending, 0)
                self.assertEqual(r.quarantined_format2_frames, 0)
                self.assertGreater(r.bad_frames, 0)

    def test_other_direction_and_unknown_format_remain_unsupported(self):
        for envelope in (opaque_frame(b"\x40\x01\x00\x00", inbound=False),
                         opaque_frame(b"\x40\x01\x00\x00", version=3)):
            r = FrameReassembler()
            self.assertEqual(r.feed(envelope + build_frame(b"next")), [b"next"])
            self.assertEqual(r.unsupported_format_headers, 1)
            self.assertEqual(r.quarantined_format2_frames, 0)

    def test_partial_timeout_drops_only_stale_buffer(self):
        opaque = opaque_frame(bytes(120))
        r = FrameReassembler()
        self.assertEqual(r.feed(opaque[:20], now=100), [])
        self.assertEqual(r.pending, 20)
        self.assertEqual(r.feed(b"", now=111.99), [])
        self.assertEqual(r.feed(build_frame(b"next"), now=112), [b"next"])
        self.assertEqual(r.format2_partial_timeouts, 1)
        self.assertEqual(r.dropped_bytes, 20)
        self.assertEqual(r.bad_frames, 1)
        self.assertEqual(r.unsupported_format_headers, 1)
        self.assertEqual(r.quarantined_format2_frames, 0)

    def test_completed_candidate_clears_timeout_state(self):
        opaque = opaque_frame(bytes(120))
        r = FrameReassembler()
        self.assertEqual(r.feed(opaque[:20], now=100), [])
        self.assertEqual(r.feed(opaque[20:], now=111), [])
        self.assertEqual(r.feed(build_frame(b"next"), now=124), [b"next"])
        self.assertEqual(r.format2_partial_timeouts, 0)
        self.assertEqual(r.quarantined_format2_frames, 1)

    def test_offline_partial_is_deterministically_pending(self):
        opaque = opaque_frame(bytes(120))
        r = FrameReassembler()
        self.assertEqual(r.feed(opaque[:20]), [])
        self.assertEqual(r.feed(b""), [])
        self.assertEqual(r.pending, 20)
        self.assertEqual(r.format2_partial_timeouts, 0)
        self.assertEqual(r.feed(opaque[20:] + build_frame(b"next")), [b"next"])

    def test_invalid_length_never_holds_next_frame(self):
        for size in (0, 4, 7, 9, 65532):
            header = bytearray(GEN5_PROFILE.build_header(size))
            header[1] = 2
            header[4:6] = b"\x01\x00"
            header[6:8] = crc16_modbus(header[:6]).to_bytes(2, "little")
            r = FrameReassembler()
            self.assertEqual(r.feed(bytes(header) + build_frame(b"next")), [b"next"])
            self.assertEqual(r.pending, 0)
            self.assertEqual(r.quarantined_format2_frames, 0)

    def test_maximum_bounded_envelope(self):
        opaque = opaque_frame(bytes(65520))
        self.assertEqual(len(opaque), 65532)
        r = FrameReassembler()
        self.assertEqual(r.feed(opaque[:-1]), [])
        self.assertEqual(r.pending, len(opaque) - 1)
        self.assertEqual(r.feed(opaque[-1:] + build_frame(b"next")), [b"next"])
        self.assertEqual(r.quarantined_format2_bytes, len(opaque))

    def test_gen4_and_format1_are_unchanged(self):
        for profile in (GEN4_PROFILE, GEN5_PROFILE):
            inner = bytes(range(256))
            frame = build_frame(inner, profile)
            r = FrameReassembler(profile)
            self.assertEqual(r.feed(frame[:8], now=0), [])
            self.assertEqual(r.feed(frame[8:], now=30), [inner])
            self.assertEqual(r.quarantined_format2_frames, 0)
            self.assertEqual(r.format2_partial_timeouts, 0)


if __name__ == "__main__":
    unittest.main()
