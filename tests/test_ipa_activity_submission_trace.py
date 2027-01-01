"""Synthetic fixtures for the submission audit. No vendor binary required."""
import struct
import unittest
from types import SimpleNamespace

from tools.ipa_activity_candidate_trace import Trace
from tools.ipa_activity_submission_trace import BODY, fields, inline_eight, keys, selector, source_literal


def literal(value):
    lanes = struct.unpack("<4H", value)
    return [(0xF2800008 if i else 0xD2800008) | (i << 21) | (n << 5)
            for i, n in enumerate(lanes)] + [0xD2FD0009]


def stub_fixture():
    buf = bytearray(512)
    img = SimpleNamespace(data=buf, text_base=4096,
                          sections=[("__TEXT", "__text", 4096, 128, 0),
                                    ("__TEXT", "__objc_stubs", 4224, 32, 128)])
    img.locate = lambda va, n: va - 4096 if 4096 <= va <= 4608 - n else None
    struct.pack_into("<II", buf, 0, 0x94000001, 0x1400001F)  # BL to veneer, B to stub
    struct.pack_into("<II", buf, 128, 0x90000001, 0xF9408021)  # x1 -> slot +256
    struct.pack_into("<I", buf, 144, 0xD61F0200)
    struct.pack_into("<Q", buf, 256, 288)
    buf[288:293] = b"test\0"
    return Trace(img)


class SubmissionTraceTests(unittest.TestCase):
    def test_decode_immediate_does_not_assume_one_value(self):
        for word in (b"activity", b"abcdefgh"):
            self.assertEqual(inline_eight(literal(word)), word.decode())

    def test_bad_tag_wrong_register_and_lane_rejected(self):
        for idx, mask in [(4, 1 << 13), (4, 1), (3, 1), (2, 1 << 21), (0, 1 << 29)]:
            words = literal(b"activity")
            words[idx] ^= mask
            with self.subTest(idx=idx, mask=mask), self.assertRaises(ValueError):
                inline_eight(words)

    def test_missing_lane_and_non_ascii_rejected(self):
        for words in [literal(b"activity")[:-1], literal(b"station\xff")]:
            with self.assertRaises(ValueError):
                inline_eight(words)

    def test_nine_byte_source_spans_two_registers(self):
        moves = [0xD28EAC29, 0xF2ADEE89, 0xF2CEA569, 0xF2ECAE69, 0xD2800E4A, 0xF2FD200A]
        self.assertEqual(source_literal(moves), "auto+user")
        moves[4] ^= 1 << 5
        self.assertEqual(source_literal(moves), "auto+uses")

    def test_source_tag_register_padding_and_truncation(self):
        moves = [0xD28EAC29, 0xF2ADEE89, 0xF2CEA569, 0xF2ECAE69, 0xD2800E4A, 0xF2FD200A]
        for idx, mask in [(5, 1 << 13), (4, 1), (4, 1 << 13), (3, 1 << 21)]:
            changed = moves.copy()
            changed[idx] ^= mask
            with self.subTest(idx=idx, mask=mask), self.assertRaises(ValueError):
                source_literal(changed)
        with self.assertRaises(ValueError):
            source_literal(moves[:-1])

    def test_selector_identity_includes_terminator(self):
        t = stub_fixture()
        self.assertEqual(selector(t, 4096, "test"), 4352)
        with self.assertRaises(ValueError):
            selector(t, 4096, "tes")

    def test_stub_outside_section_wrong_register_and_branch_rejected(self):
        for offset in [4, 132, 144]:
            t = stub_fixture()
            t.image.data[offset] ^= 1
            with self.subTest(offset=offset), self.assertRaises(ValueError):
                selector(t, 4096, "test")
        t = stub_fixture()
        t.image.sections.pop()
        with self.assertRaises(ValueError):
            selector(t, 4096, "test")

    def test_coding_keys_must_belong_to_expected_type(self):
        for parent in (200, 300):
            t = SimpleNamespace(rebase=lambda _: 100, name=lambda _: "CodingKeys",
                                rel={104: parent, 304: 200}.__getitem__,
                                word=lambda addr: 0x42 if addr == 300 else 17,
                                fields=lambda _: BODY)
            keys(t, 40, 200, BODY)
            with self.assertRaises(ValueError):
                keys(t, 40, 400, BODY)
            with self.assertRaises(ValueError):
                keys(t, 40, 200, BODY[::-1])

    def test_extra_sport_id_or_bad_offset_vector_rejected(self):
        for names, vector in [(BODY + ["sportId"], 2), (BODY, 3)]:
            t = SimpleNamespace(fields=lambda _: names, word={20: len(names), 24: vector}.__getitem__)
            with self.assertRaises(ValueError):
                fields(t, 0, BODY)


if __name__ == "__main__":
    unittest.main()
