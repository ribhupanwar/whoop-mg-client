"""V20 optical Group 3 competing wire offsets: diagnostic-only tests."""
import struct
import unittest

from whoop.records import v20_group3_alignment_candidates


class TestV20Group3Alignment(unittest.TestCase):
    def test_both_candidate_offsets_are_preserved(self):
        frame = bytearray(2128)
        frame[0] = 0x2F
        frame[1] = 20
        for i in range(25):
            struct.pack_into("<I", frame, 1304 + 4*i, 50000+i)
            struct.pack_into("<I", frame, 1504 + 4*i, 43000+i)
        candidates = v20_group3_alignment_candidates(frame)
        self.assertIsNotNone(candidates)
        self.assertEqual(candidates["capture_candidate_1304_1504"][0][0], 50000)
        self.assertEqual(candidates["capture_candidate_1304_1504"][1][-1], 43024)
        self.assertNotEqual(
            candidates["existing_1305_1505"][0],
            candidates["capture_candidate_1304_1504"][0],
        )

    def test_rejects_non_v20_shapes(self):
        self.assertIsNone(v20_group3_alignment_candidates(b""))
        frame = bytearray(2128)
        frame[0] = 0x2F
        frame[1] = 21
        self.assertIsNone(v20_group3_alignment_candidates(frame))


if __name__ == "__main__":
    unittest.main()
