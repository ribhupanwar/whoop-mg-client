"""Small synthetic image using the observed startup/exception instruction shapes."""
import hashlib
import struct
import unittest

from tools.firmware_static_map import FAULT_PREFIX, validate_static_mapping

BASE = 0x49000


def fixture():
    # Synthetic sparse image; no manufacturer firmware distributed.
    image = bytearray(0xA2600)
    vectors = [0x10009C40, 0x4A4D9, 0xEB56D, 0xEB4ED, 0xEB50D, 0xEB52D, 0xEB54D] + [0] * 9
    struct.pack_into("<16I", image, 0x200, *vectors)
    image[0x14D8:0x14E2] = bytes.fromhex("114812490160d1f800d0")
    struct.pack_into("<II", image, 0x1520, 0xE000ED08, 0x49200)
    for offset, branch in zip(range(0xA24EC, 0xA256D, 0x20),
                              ("fff785bf", "fff775bf", "fff765bf", "fff755bf", "fff745bf")):
        wrapper = FAULT_PREFIX + bytes.fromhex(branch)
        image[offset:offset + len(wrapper)] = wrapper
    image[0xA2410:0xA2414] = bytes.fromhex("2de97041")
    return image


class FirmwareStaticMapTests(unittest.TestCase):
    def check(self, image=None, base=BASE, sha=None):
        data = bytes(fixture() if image is None else image)
        return validate_static_mapping(data, base=base,
                                       expected_sha256=sha or hashlib.sha256(data).hexdigest())

    def test_observed_mapping_shape(self):
        result = self.check()
        self.assertTrue(result["static_mapping_verified"])
        self.assertEqual(result["vector_table"], 0x49200)
        self.assertEqual(result["reset_file_offset"], 0x14D8)
        self.assertEqual(result["common_exception_handler"], 0xEB410)
        for gate in ("runtime_mapping_verified", "manufacturer_authenticity_verified", "installation_authorized"):
            self.assertFalse(result[gate])

    def test_wrong_bases(self):
        for base in (0, -0x200, BASE + 0x200, BASE + 1):
            with self.subTest(base=base), self.assertRaises(ValueError):
                self.check(base=base)

    def test_hash_mismatch(self):
        with self.assertRaises(ValueError):
            self.check(sha="0" * 64)

    def test_wrong_vtor_value_and_instruction(self):
        for offset in (0x1520, 0x1524, 0x14DC, 0x14DE):
            image = fixture()
            image[offset] ^= 1
            with self.subTest(offset=offset), self.assertRaises(ValueError):
                self.check(image)

    def test_exception_prefix_and_branch_must_match(self):
        for offset in (0xA24EC, 0xA2502, 0xA2410):
            image = fixture()
            image[offset] ^= 1
            with self.subTest(offset=offset), self.assertRaises(ValueError):
                self.check(image)

    def test_non_thumb_and_duplicate_vectors(self):
        for pointer in (0xEB56C, 0xEB4ED, 0xFFFFFFFF):
            image = fixture()
            struct.pack_into("<I", image, 0x208, pointer)
            with self.subTest(pointer=pointer), self.assertRaises(ValueError):
                self.check(image)

    def test_truncated_image(self):
        with self.assertRaises(ValueError):
            self.check(fixture()[:0x1530])


if __name__ == "__main__":
    unittest.main()
