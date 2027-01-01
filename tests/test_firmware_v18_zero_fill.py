import unittest

from tools.firmware_v18_wire_evidence import FIRMWARE_SHA256, inspect_v18_writer


class V18WriterZeroFillTests(unittest.TestCase):
    def inspect(self, raw):
        return inspect_v18_writer(bytes(raw), reference_image_sha256=FIRMWARE_SHA256)

    def frame(self):
        raw = bytearray(112)
        raw[:2] = b"\x2f\x12"
        return raw

    def test_pinned_explicit_zero_stores(self):
        raw = self.frame()
        # Every neighboring populated field can be nonzero.
        raw[74] = 98
        raw[96:102] = bytes((1, 2, 3, 4, 128, 35))
        raw[105:109] = bytes((1, 2, 3, 4))
        self.assertEqual(self.inspect(raw).writer_zero_fill_conflicts, ())

    def test_every_conflicting_offset_is_retained(self):
        raw = self.frame()
        expected = (*range(75, 96), 102, 103, 104, 109, 110, 111)
        for i in expected:
            raw[i] = 255
        evidence = self.inspect(raw)
        self.assertEqual(evidence.writer_zero_fill_conflicts, expected)
        self.assertEqual(evidence.raw_inner, bytes(raw))
        self.assertEqual(len(expected), 27)

    def test_no_conflicts_in_other_offsets(self):
        raw = self.frame()
        expected = set((*range(75, 96), 102, 103, 104, 109, 110, 111))
        for i in range(2, 112):
            if i not in expected:
                raw[i] = 0xA5
        self.assertEqual(self.inspect(raw).writer_zero_fill_conflicts, ())


if __name__ == "__main__":
    unittest.main()
