"""Small synthetic fixtures for the pinned cycle checks. No private input needed."""
import struct
import unittest
from types import SimpleNamespace

from tools.ipa_activity_candidate_trace import Trace
from tools.ipa_activity_cycle_trace import (
    array_element, check_layout, check_transfer, symbolic, verify_import_call,
)


def trace():
    data = bytearray(512)
    image = SimpleNamespace(data=data, text_base=4096,
                            sections=[("__TEXT", "__text", 4096, 128, 0)])
    image.locate = lambda va, n: va - 4096 if 4096 <= va <= 4608 - n else None
    image.relative = lambda va: va + struct.unpack_from("<i", data, image.locate(va, 4))[0]
    image.identifier = lambda va: "Item" if va == 4496 else None
    struct.pack_into("<i", data, 328, 400 - 328)  # descriptor + 8 -> name
    return Trace(image)


def array_fixture(kind):
    t = trace()
    data = t.image.data
    data[128:132] = b"Say" + bytes([kind])
    struct.pack_into("<i", data, 132, (320 if kind == 1 else 240) - 132)
    struct.pack_into("<Q", data, 240, 320)
    data[136:140] = b"GSg\0"
    return t


class CycleTraceTests(unittest.TestCase):
    def test_direct_and_indirect_record_arrays(self):
        for kind in (1, 2):
            t = array_fixture(kind)
            self.assertEqual(array_element(t, 4224, "Item", optional=True), 4416)
            with self.assertRaises(ValueError):
                array_element(t, 4224, "Item", optional=False)
            t.image.data[137] = 0
            self.assertEqual(array_element(t, 4224, "Item", optional=False), 4416)

    def test_reject_wrong_kind_owner_and_imported_slot(self):
        with self.assertRaises(ValueError):
            symbolic(array_fixture(3), 4227, "Item")
        with self.assertRaises(ValueError):
            array_element(array_fixture(1), 4224, "Other", optional=True)
        t = array_fixture(2)
        struct.pack_into("<Q", t.image.data, 240, (1 << 63) | 320)
        with self.assertRaises(ValueError):
            array_element(t, 4224, "Item", optional=True)

    def test_layout_is_checked_against_value_witness_and_field_vector(self):
        t = trace()
        data = t.image.data
        struct.pack_into("<i", data, 332, -332)  # descriptor + 12 -> accessor
        struct.pack_into("<II", data, 0, 0x90000000, 0x91040000)  # x0 = 4096 + 256
        struct.pack_into("<Q", data, 248, 128)
        struct.pack_into("<Q", data, 200, 48)
        struct.pack_into("<Q", data, 264, 320)
        struct.pack_into("<II", data, 340, 2, 2)
        struct.pack_into("<II", data, 272, 0, 24)
        t.fields = lambda desc: {"first": 0, "second": 1}
        self.assertEqual(check_layout(t, 4416, 48, {"second": 24}), 4352)
        for stride, expected in [(40, {"second": 24}), (48, {"second": 0}),
                                 (48, {"third": 24})]:
            with self.assertRaises(ValueError):
                check_layout(t, 4416, stride, expected)

    def test_optional_payload_and_tag_round_trip(self):
        # Synthetic source +144 to destination +0, stack slots 0 and 8.
        t = trace()
        struct.pack_into("<8I", t.image.data, 0, 0xF8400388, 0xF90003E8, 0x38408388,
                         0xB9000BE8, 0xF94003E9, 0xF9001109, 0xB9400BE9, 0x3900A109)
        check_transfer(t, 4096, 0, 16, 144, 0, 0, 8)
        for i in range(8):
            t.image.data[i * 4] ^= 1
            with self.subTest(word=i), self.assertRaises(ValueError):
                check_transfer(t, 4096, 0, 16, 144, 0, 0, 8)
            t.image.data[i * 4] ^= 1

    def test_reject_overlap_out_of_bounds_or_unaligned(self):
        for args in [(144, 0, 8, 12), (144, 0, 8, -4), (320, 0, 8, 16),
                     (144, 248, 8, 16), (145, 0, 8, 16), (144, 0, 624, 16)]:
            with self.subTest(args=args), self.assertRaisesRegex(ValueError, "layout"):
                check_transfer(trace(), 4096, 0, 16, *args)

    def test_tail_branch_is_not_a_call(self):
        t = trace()
        t.image.sections.append(("__TEXT", "__stubs", 4224, 12, 128))
        struct.pack_into("<I", t.image.data, 0, 0x14000020)
        struct.pack_into("<III", t.image.data, 128, 0x90000010, 0xF9408210, 0xD61F0200)
        struct.pack_into("<Q", t.image.data, 256, 1 << 63)
        pool = (b"\x01\0\0\0_example\0", 0, 4, 1)
        verify_import_call(t, pool, 4096, "_example", kind="B")
        with self.assertRaises(ValueError):
            verify_import_call(t, pool, 4096, "_example")
