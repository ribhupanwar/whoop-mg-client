"""Synthetic coverage for the offline candidate trace, without a vendor IPA."""
import io
import struct
import unittest
import warnings
import zipfile
from types import SimpleNamespace

from tools.ipa_activity_candidate_trace import (BINARY, Trace, address_pair, audit,
                                                import_pool, matches_bind, verify_decode_call,
                                                verify_key)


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


def fixture_pool(symbol=b"_test\0", kind=1):
    data = bytearray(48)
    struct.pack_into("<II", data, 16, 1, 16)
    data.extend(struct.pack("<7I", 0, 28, 32, 36, 1, kind, 0))
    data.extend(struct.pack("<II", 0, 1))
    data.extend(symbol)
    struct.pack_into("<IIII", data, 32, 0x80000034, 16, 48, len(data) - 48)
    return data


class WorkoutDecoderTests(unittest.TestCase):
    def test_chained_import_name_and_termination(self):
        pool = import_pool(fixture_pool())
        self.assertTrue(matches_bind(pool, 1 << 63 | 8 << 51, "_test"))
        self.assertFalse(matches_bind(pool, 1 << 63, "_tes"))
        self.assertFalse(matches_bind(import_pool(fixture_pool(b"_test")), 1 << 63, "_test"))

    def test_refuse_bad_fixup_tables(self):
        for data in (fixture_pool()[:-1], fixture_pool(kind=3), fixture_pool(b"")):
            with self.subTest(size=len(data)), self.assertRaises(ValueError):
                import_pool(data)

    def test_refuse_rebase_addend_invalid_ordinal_and_name(self):
        data = fixture_pool()
        pool = import_pool(data)
        for raw in (0, 1 << 63 | 1 << 24, 1 << 63 | 1):
            with self.subTest(raw=raw), self.assertRaises(ValueError):
                matches_bind(pool, raw, "_test")
        struct.pack_into("<I", data, 80, 128 << 9)
        with self.assertRaises(ValueError):
            matches_bind(pool, 1 << 63, "_test")

    def test_direct_and_veneer_stub_must_match_overload(self):
        t = synthetic_trace()
        t.image.sections.append(("__TEXT", "__stubs", 0x1040, 12, 64))
        pool = import_pool(fixture_pool(b"_$ss22KeyedDecodingContainerVexpected\0"))
        struct.pack_into("<III", t.image.data, 0, 0x94000010, 0x94000001, 0x1400000E)
        struct.pack_into("<III", t.image.data, 64, 0x90000010, 0xF9404210, 0xD61F0200)
        struct.pack_into("<Q", t.image.data, 128, 1 << 63)
        for pc in (0x1000, 0x1004):
            verify_decode_call(t, pool, pc, "expected")
            with self.assertRaises(ValueError):
                verify_decode_call(t, pool, pc, "wrong")
        struct.pack_into("<I", t.image.data, 8, 0x14000000)
        with self.assertRaises(ValueError):
            verify_decode_call(t, pool, 0x1004, "expected")

    def test_key_ordinal_and_argument_path(self):
        t = synthetic_trace()
        struct.pack_into("<6I", t.image.data, 0, 0x52800048, 0x39020268, 0x91020260,
                         0xAA1903E1, 0xAA1A03F4, 0xAA1C03F5)
        self.assertEqual(verify_key(t, 0x1000, 2, 0, False), 0x1018)
        with self.assertRaises(ValueError):
            verify_key(t, 0x1000, 3, 0, False)
        struct.pack_into("<I", t.image.data, 8, 0x91020261)
        with self.assertRaises(ValueError):
            verify_key(t, 0x1000, 2, 0, False)
