import struct
import unittest

from whoop.research_firmware_r22 import PINNED_IMAGE_SHA256, inspect_writer_layout


def frame(tag):
    raw = bytearray(176)
    raw[:2] = b"\x2f\x16"
    raw[13] = tag
    return raw


def inspect(raw):
    return inspect_writer_layout(bytes(raw), reference_image_sha256=PINNED_IMAGE_SHA256)


class FirmwareR22WriterTests(unittest.TestCase):
    def test_tag3_excludes_both_unwritten_slots(self):
        raw = frame(3)
        for start, anchor in ((15, 100), (67, 200)):
            struct.pack_into("<I23h", raw, start, anchor, *([1] * 23))
            raw[start + 50:start + 52] = b"\xff\x7f"
        struct.pack_into("<I", raw, 119, 0xA0000011)
        obs = inspect(raw)
        self.assertEqual([len(w.written_deltas) for w in obs.windows], [23, 23])
        self.assertEqual([w.unwritten_slot for w in obs.windows], [b"\xff\x7f"] * 2)
        self.assertEqual([w.unambiguous_prefix_bits[-1] for w in obs.windows], [123, 223])
        self.assertEqual([w.first_ambiguous_index for w in obs.windows], [None, None])
        self.assertEqual(obs.status_word_raw, 0xA0000011)
        self.assertEqual(obs.sleepflag_code_raw, 1)
        self.assertEqual(obs.raw_body, bytes(raw[13:]))

    def test_common_writer_status_and_rail_prefix(self):
        for tag in (1, 2, 4):
            raw = frame(tag)
            struct.pack_into("<I49h", raw, 15, 0xFFFFFFFF, 1, -32768, *([1] * 47))
            struct.pack_into("<I", raw, 117, 0x60000000)
            obs = inspect(raw)
            self.assertEqual(obs.sleepflag_code_raw, 3)
            self.assertEqual(len(obs.windows[0].written_deltas), 49)
            self.assertEqual(obs.windows[0].first_ambiguous_index, 2)
            self.assertEqual(obs.windows[0].unambiguous_prefix_bits, (0xFFFFFFFF, 0))
            self.assertEqual(obs.windows[0].unwritten_slot, b"")

    def test_scope_is_exact_and_opt_in(self):
        raw = frame(3)
        self.assertIsNone(inspect_writer_layout(bytes(raw), reference_image_sha256="other"))
        self.assertIsNone(inspect(raw[:-1]))
        for offset, value in ((0, 0x2B), (1, 18), (13, 6), (14, 1)):
            other = bytearray(raw)
            other[offset] = value
            self.assertIsNone(inspect(other))


if __name__ == "__main__":
    unittest.main()
