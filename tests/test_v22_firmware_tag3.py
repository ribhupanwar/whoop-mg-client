"""Synthetic tests for pinned firmware tag-3 candidate layout, not physical data."""
import struct
import unittest

from whoop.records import decode_v22
from whoop.research_optical_coverage import V22LayoutCoverage


def make_frame():
    frame = bytearray(176)
    frame[:2] = b"\x2f\x16"
    struct.pack_into("<IIH", frame, 3, 23, 1769000000, 0)
    frame[13:15] = b"\x03\x00"
    for offset, anchor, delta in ((15, -12345, -2), (67, 67890, 3)):
        struct.pack_into("<i23hH", frame, offset, anchor, *([delta] * 23), 0x7FFF)
    struct.pack_into("<5I3H2B", frame, 119,
                     0x10203040, 0x11223344, 0x89ABCDEF, 0xFFFFFFFF, 0x80000000,
                     0xCAFE, 0xBEEF, 0xABCD, 0xA1, 0x5A)
    frame[147:176] = bytes(range(1, 30))
    return frame


class FirmwareTag3Tests(unittest.TestCase):
    def test_writer_view_excludes_unwritten_rail_words(self):
        frame = make_frame()
        record = decode_v22(bytes(frame))
        self.assertIsNotNone(record)
        candidate = record.tag3_firmware_layout
        self.assertIsNotNone(candidate)
        self.assertEqual([w.inner_offset for w in candidate.windows], [15, 67])
        self.assertEqual([w.first_adc for w in candidate.windows], [-12345, 67890])
        self.assertEqual([len(w.deltas) for w in candidate.windows], [23, 23])
        self.assertEqual([len(w.approximate_codes) for w in candidate.windows], [24, 24])
        self.assertEqual([w.approximate_codes[-1] for w in candidate.windows],
                         [-12391, 67959])
        self.assertTrue(all(w.first_ambiguous_index is None for w in candidate.windows))
        self.assertEqual(candidate.unwritten_words_raw, (0x7FFF, 0x7FFF))
        self.assertEqual(candidate.signal_words_raw,
                         (0x10203040, 0x11223344, 0x89ABCDEF, 0xFFFFFFFF, 0x80000000))
        self.assertEqual(candidate.metadata_words_raw, (0xCAFE, 0xBEEF, 0xABCD))
        self.assertEqual(candidate.flags_raw, (0xA1, 0x5A))
        self.assertEqual(candidate.opaque_tail, bytes(range(1, 30)))
        self.assertEqual(record.raw_body, bytes(frame[13:]))
        # Preserve both hypotheses: the current main writer-prefix view and
        # the separate raw legacy interpretation of the unwritten words.
        self.assertEqual([len(w.deltas) for w in record.tagged_fields.windows], [23, 23])
        self.assertEqual([w.first_ambiguous_index for w in record.tagged_fields.windows], [None, None])
        self.assertEqual([len(w.deltas) for w in record.legacy_tag3_windows], [24, 24])
        self.assertEqual([w.first_ambiguous_index for w in record.legacy_tag3_windows],
                         [24, 24])

    def test_real_writer_rail_is_still_ambiguous(self):
        frame = make_frame()
        struct.pack_into("<h", frame, 19, -32768)
        record = decode_v22(bytes(frame))
        self.assertEqual(record.tag3_firmware_layout.windows[0].first_ambiguous_index, 1)
        coverage = V22LayoutCoverage()
        coverage.record(record)
        self.assertEqual(coverage.summary()["tag3_firmware_layout_candidate"], {
            "frames": 1, "writer_candidate_samples": 48,
            "unwritten_nonzero_words": 2, "unwritten_rail_words": 2,
        })

    def test_unknown_layout_remains_opaque(self):
        frame = make_frame()
        frame[14] = 1
        record = decode_v22(bytes(frame))
        self.assertIsNone(record.tag3_firmware_layout)
        coverage = V22LayoutCoverage()
        coverage.record(record)
        self.assertEqual(coverage.summary()["tag3_firmware_layout_candidate"]["frames"], 0)
        frame[14] = 0
        frame[13] = 6
        self.assertIsNone(decode_v22(bytes(frame)).tag3_firmware_layout)
        self.assertIsNone(decode_v22(bytes(frame[:-1])))


if __name__ == "__main__":
    unittest.main()
