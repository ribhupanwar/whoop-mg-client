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

    def test_real_capture_alignment(self):
        # Exact Group 3 excerpts from the first complete real V20 frame.
        frame = bytearray(2128)
        frame[0], frame[1] = 0x2F, 20
        frame[1304:1405] = bytes.fromhex("00dc000000c5000000ee000000c9000000ed000000e1000000de000000ea000000d0000000e4000000d6000000e6000000da000000d2000000ca000000e0000000e2000000c1000000f5000000e5000000de000000d1000000cc000000df000000cb000000")
        frame[1504:1605] = bytes.fromhex("00b5000000c6000000c9000000cb000000bb000000c9000000b5000000b4000000c4000000b9000000c7000000c6000000cc000000c4000000be000000b7000000c2000000ce000000c0000000c8000000d4000000bc000000bb000000cb000000ab000000")
        candidates = v20_group3_alignment_candidates(frame)
        self.assertEqual(candidates["existing_1305_1505"][0][:3], (220, 197, 238))
        self.assertEqual(candidates["existing_1305_1505"][1][:3], (181, 198, 201))
        self.assertEqual(candidates["capture_candidate_1304_1504"][0][:3], (56320, 50432, 60928))
        self.assertTrue(all(v % 256 == 0 for channel in candidates["capture_candidate_1304_1504"] for v in channel))

    def test_rejects_non_v20_shapes(self):
        self.assertIsNone(v20_group3_alignment_candidates(b""))
        frame = bytearray(2128)
        frame[0] = 0x2F
        frame[1] = 21
        self.assertIsNone(v20_group3_alignment_candidates(frame))


if __name__ == "__main__":
    unittest.main()
