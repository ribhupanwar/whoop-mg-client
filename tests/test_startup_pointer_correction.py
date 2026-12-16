import hashlib
import struct
import unittest

from whoop import research_pip_startup as probe


class StartupPointerCorrectionTests(unittest.TestCase):
    def image(self):
        image = bytearray(probe.REFERENCE_SIZE)
        struct.pack_into("<I", image, 0x204, probe.STATIC_BASE + probe.RESET_OFFSET + 1)
        image[probe.RESET_OFFSET:probe.RESET_OFFSET + len(probe.RESET_PREFIX)] = probe.RESET_PREFIX
        struct.pack_into("<II", image, 0x1520, 0xE000ED08, probe.STATIC_BASE + 0x200)
        struct.pack_into("<IIIII", image, 0x152C, 0x1E7424, 0x10060000,
                         0x1006950C, 0x10069510, 0x10121B5C)
        image[0x7D260:0x7D264] = bytes.fromhex("34241110")
        image[0x7D2AC:0x7D2B0] = bytes.fromhex("b4251110")
        return image

    def test_exact_little_endian_pointer_words_and_boot_coverage(self):
        report = probe._inspect(self.image())
        for target, address in zip(report["targets"][:2], ("0x10112434", "0x101125b4")):
            self.assertEqual(target["address"], address)
            self.assertEqual(target["known_bytes_after_shown_loops"], 384)
            self.assertEqual(target["status"], "all_zero_after_shown_loops")
            self.assertEqual(target["value_digest_after_shown_loops"], hashlib.sha256(bytes(384)).hexdigest())
            self.assertFalse(target["initial_state_at_model_call_verified"])
        self.assertEqual(report["target_pointer_candidates"][0]["raw_pointer_offsets"], ["0x7d260"])
        self.assertEqual(report["target_pointer_candidates"][1]["raw_pointer_offsets"], ["0x7d2ac"])

    def test_mistranscribed_pointer_is_rejected(self):
        image = self.image()
        struct.pack_into("<I", image, 0x7D260, 0x11102434)
        with self.assertRaisesRegex(ValueError, "scratch literal"):
            probe._inspect(image)
