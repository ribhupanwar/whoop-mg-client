"""R22 layout recognition must agree with actually supported subversions.

Constructed byte fixtures, not device measurements. Unknown variants retain
their raw body for later firmware-specific investigation.
"""
import unittest

from whoop.raw_pipeline_diagnostics import RawPipelineAudit
from whoop.records import decode_v22


def fixture(tag, subversion=0, channel=0):
    inner = bytearray(176)
    inner[0:2] = bytes((0x2F, 22))
    inner[13] = tag
    inner[14] = subversion
    inner[133] = channel  # R22 v9 channel; raw-body offset 120.
    inner[175] = 0xA5    # Opaque tail must survive either classification.
    return bytes(inner)


class V22LayoutClassificationTests(unittest.TestCase):
    def test_known_tag_with_unsupported_subversion_remains_opaque(self):
        for tag in range(1, 7):
            with self.subTest(tag=tag):
                inner = fixture(tag, subversion=1)
                record = decode_v22(inner)
                self.assertIsNotNone(record)
                self.assertIsNone(record.tagged_fields)
                self.assertIsNone(record.queued_optical)
                self.assertEqual(record.raw_body, inner[13:])
                self.assertFalse(record.has_known_layout)

    def test_supported_tagged_layouts_remain_known(self):
        for tag in range(1, 7):
            with self.subTest(tag=tag):
                record = decode_v22(fixture(tag))
                self.assertIsNotNone(record.tagged_fields)
                self.assertTrue(record.has_known_layout)

    def test_tag3_writer_prefix_and_unassigned_words_are_independent(self):
        inner = bytearray(fixture(3))
        inner[15:19] = (100).to_bytes(4, "little")
        inner[67:71] = (200).to_bytes(4, "little")
        inner[19:21] = (1).to_bytes(2, "little", signed=True)
        inner[65:67] = (0x8000).to_bytes(2, "little")
        inner[117:119] = (0x7FFF).to_bytes(2, "little")
        record = decode_v22(bytes(inner))
        windows = record.tagged_fields.windows
        self.assertEqual([len(w.deltas) for w in windows], [23, 23])
        self.assertEqual([len(w.approximate_codes) for w in windows], [24, 24])
        self.assertEqual([w.unassigned_trailing_word_raw for w in windows], [0x8000, 0x7FFF])
        self.assertEqual([w.first_ambiguous_index for w in windows], [None, None])
        self.assertEqual(windows[0].approximate_codes[-1], 101)
        self.assertEqual(record.raw_body, bytes(inner[13:]))
        inner[19:21] = (0x8000).to_bytes(2, "little")
        self.assertEqual(decode_v22(bytes(inner)).tagged_fields.windows[0].first_ambiguous_index, 1)
        for tag in (1, 2, 4, 5):
            for window in decode_v22(fixture(tag)).tagged_fields.windows:
                self.assertIsNone(window.unassigned_trailing_word_raw)

    def test_queued_layout_needs_supported_subversion_and_channel(self):
        for channel in range(6):
            with self.subTest(channel=channel):
                self.assertTrue(decode_v22(fixture(9, channel=channel)).has_known_layout)
        self.assertFalse(decode_v22(fixture(9, subversion=1, channel=1)).has_known_layout)
        self.assertFalse(decode_v22(fixture(9, channel=6)).has_known_layout)
        self.assertFalse(decode_v22(fixture(0xFE)).has_known_layout)

    def test_pipeline_counts_opaque_variants_as_unknown_without_dropping_them(self):
        audit = RawPipelineAudit()
        for inner in (fixture(3), fixture(3, subversion=1), fixture(0xFE)):
            audit.ingest_inner("fd4b0005_data", inner, from_jsonl_frame=True)
        self.assertEqual(audit.jsonl_frames, 3)
        self.assertEqual(audit.parsed_historical_versions[22], 3)
        self.assertEqual(audit.decoded_by_route["v22_known"], 1)
        self.assertEqual(audit.decoded_by_route["v22_unknown"], 2)
        self.assertFalse(audit.rejected_by_route)


if __name__ == "__main__":
    unittest.main()
