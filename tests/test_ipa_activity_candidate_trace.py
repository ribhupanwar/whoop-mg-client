"""Synthetic coverage for the offline candidate trace, without a vendor IPA."""
import io
import struct
import unittest
import warnings
import zipfile
from types import SimpleNamespace

from tools.ipa_activity_candidate_trace import BINARY, Trace, address_pair, audit


def synthetic_trace():
    image = SimpleNamespace(data=bytearray(256), text_base=0x1000,
                            sections=[("__TEXT", "__text", 0x1000, 64, 0)])
    image.locate = lambda va, size: va - 0x1000 if 0x1000 <= va <= 0x1100 - size else None
    image.relative = lambda va: va + struct.unpack_from("<i", image.data, image.locate(va, 4))[0]
    return Trace(image)


class CandidateTraceTests(unittest.TestCase):
    def test_page_and_scaled_load_are_distinct(self):
        self.assertEqual(address_pair(0x1FF0, 0x90000008, 0x91001108, 8), 0x1004)
        self.assertEqual(address_pair(0x1FF0, 0x90000008, 0xF9401108, 8, load=True), 0x1020)
        with self.assertRaises(ValueError):
            address_pair(0x1FF0, 0x90000008, 0xF9401108, 8)

    def test_reject_wrong_base_destination_and_shift(self):
        for word in (0x91001128, 0x91001109, 0x91401108):
            with self.subTest(word=word), self.assertRaises(ValueError):
                address_pair(0x1000, 0x90000008, word, 8)

    def test_branch_kind_alignment_and_range(self):
        t = synthetic_trace()
        struct.pack_into("<III", t.image.data, 0, 0x14000002, 0x94000001, 0x14000010)
        self.assertEqual(t.branch(0x1000), 0x1008)
        self.assertEqual(t.branch(0x1004, "BL"), 0x1008)
        for va in (0x1001, 0x1004, 0x1008, 0x1040):
            with self.subTest(va=va), self.assertRaises(ValueError):
                t.branch(va)

    def test_rebase_ignores_chain_distance_and_rejects_bind_or_outside(self):
        t = synthetic_trace()
        struct.pack_into("<Q", t.image.data, 0, 2 << 51 | 0x40)
        self.assertEqual(t.rebase(0x1000), 0x1040)
        for raw in (0, 1 << 63 | 64, 1 << 36 | 64, 0x100):
            struct.pack_into("<Q", t.image.data, 0, raw)
            with self.subTest(raw=raw), self.assertRaises(ValueError):
                t.rebase(0x1000)

    def test_literal_is_terminated_and_mapped(self):
        t = synthetic_trace()
        t.image.data[32:40] = b"flag-v2\0"
        t.literal(0x1020, "flag-v2")
        for addr, text in [(0x1020, "flag"), (0x10FC, "flag")]:
            with self.assertRaises(ValueError):
                t.literal(addr, text)

    def test_malformed_reflection_stride_and_count(self):
        t = synthetic_trace()
        struct.pack_into("<I", t.image.data, 16, 48)
        for stride, count in [(4, 2), (12, 129), (12, 16)]:
            struct.pack_into("<HI", t.image.data, 74, stride, count)
            with self.subTest(stride=stride, count=count), self.assertRaises(ValueError):
                t.fields(0x1000)

    def test_reject_missing_duplicate_and_unpinned_executables(self):
        for count, message in [(0, "exactly one"), (1, "size"), (2, "exactly one")]:
            fake = io.BytesIO()
            with warnings.catch_warnings(), zipfile.ZipFile(fake, "w") as z:
                warnings.filterwarnings("ignore", message="Duplicate name")
                for _ in range(count):
                    z.writestr(BINARY, b"not a vendor file")
            with self.subTest(count=count), self.assertRaisesRegex(ValueError, message):
                audit(fake)
