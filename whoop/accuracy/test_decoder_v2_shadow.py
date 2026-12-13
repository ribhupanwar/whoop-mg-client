"""Decoder V2 conservative envelope and layout regression tests."""
import unittest

from whoop.accuracy.decoder_v2_shadow import Verdict, inspect_wire
from whoop.accuracy.gen5_frame_validation import Frame, encode_frame


def wire(rev, length, *, tag=1, sub=0, channel=2):
    inner = bytearray(length)
    inner[0] = 0x2F
    inner[1] = rev
    if rev == 22 and length == 176:
        inner[13], inner[14], inner[133] = tag, sub, channel
    return encode_frame(Frame(field=0, inner=bytes(inner)))


class DecoderV2ShadowTests(unittest.TestCase):
    def test_supported_structural_families(self):
        for rev, length in ((18,124),(20,2128),(21,1232),(22,176),(26,76)):
            with self.subTest(revision=rev):
                self.assertEqual(inspect_wire(wire(rev,length)).verdict, Verdict.KNOWN_LAYOUT)

    def test_unknown_revision_preserves_raw(self):
        data = wire(27, 76)
        e = inspect_wire(data, "50.43.1.0")
        self.assertEqual(e.verdict, Verdict.KNOWN_ENVELOPE)
        self.assertEqual(len(e.inner), 76)
        self.assertEqual(e.firmware, "50.43.1.0")

    def test_experimental_type_51_52_never_claims_verified(self):
        for rev in (51,52):
            self.assertEqual(inspect_wire(wire(rev,76)).verdict, Verdict.EXPERIMENTAL)

    def test_v22_unknown_tag_subversion_and_channel(self):
        for kw in ({"tag":10},{"sub":1},{"tag":9,"channel":6}):
            self.assertEqual(inspect_wire(wire(22,176,**kw)).verdict, Verdict.KNOWN_ENVELOPE)

    def test_crc_corruption_and_truncation(self):
        data = wire(26,76)
        self.assertEqual(inspect_wire(data[:-1]).verdict, Verdict.INVALID)
        broken = bytearray(data)
        broken[30] ^= 0x40
        self.assertEqual(inspect_wire(bytes(broken)).verdict, Verdict.INVALID)

    def test_wrong_length_not_reinterpreted(self):
        self.assertEqual(inspect_wire(wire(26,80)).verdict, Verdict.KNOWN_ENVELOPE)


if __name__ == "__main__":
    unittest.main()
