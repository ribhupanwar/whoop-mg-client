import hashlib
import struct
import unittest
from unittest.mock import patch

from whoop import research_pip_startup as probe


def fixture(copy_source=probe.STATIC_BASE + 0x8000, copy_start=0x11102434,
            copy_end=0x111025B4, zero_start=0x111025B4, zero_end=0x11102734):
    image = bytearray(probe.REFERENCE_SIZE)
    struct.pack_into("<I", image, 0x204, probe.STATIC_BASE + probe.RESET_OFFSET + 1)
    image[probe.RESET_OFFSET:probe.RESET_OFFSET + len(probe.RESET_PREFIX)] = probe.RESET_PREFIX
    struct.pack_into("<II", image, 0x1520, 0xE000ED08, probe.STATIC_BASE + 0x200)
    struct.pack_into("<IIIII", image, 0x152C, copy_source, copy_start, copy_end, zero_start, zero_end)
    image[0x8000:0x8180] = b"\x12" * 384
    return image


class PIPStartupTests(unittest.TestCase):
    def test_reset_signature_ends_at_observed_call(self):
        self.assertEqual(probe.RESET_OFFSET + len(probe.RESET_PREFIX), 0x151C)
        self.assertEqual(probe.RESET_PREFIX[0x14F4 - probe.RESET_OFFSET:0x1506 - probe.RESET_OFFSET],
                         bytes.fromhex("0d480e490e4a50f8043b41f8043b9142f9db"))

    def test_copy_and_zero_cover_two_independent_buffers(self):
        report = probe._inspect(fixture())
        a, b, ring = report["targets"]
        self.assertEqual(a["status"], "known_nonzero_after_shown_loops")
        self.assertEqual(a["value_digest_after_shown_loops"], hashlib.sha256(b"\x12" * 384).hexdigest())
        self.assertEqual(b["status"], "all_zero_after_shown_loops")
        self.assertEqual(b["known_bytes_after_shown_loops"], 384)
        self.assertEqual(ring["status"], "not_established_by_shown_loops")
        self.assertFalse(report["runtime_mapping_verified"])
        self.assertFalse(report["publication_gate_verified"])
        self.assertFalse(a["initial_state_at_model_call_verified"])

    def test_zero_runs_after_copy(self):
        report = probe._inspect(fixture(zero_start=0x11102434, zero_end=0x111025B4))
        a = report["targets"][0]
        self.assertEqual(a["copy_overlap_bytes"], 384)
        self.assertEqual(a["zero_overlap_bytes"], 384)
        self.assertEqual(a["status"], "all_zero_after_shown_loops")
        self.assertEqual(a["value_digest_after_shown_loops"], hashlib.sha256(bytes(384)).hexdigest())

    def test_partial_unmapped_copy_remains_unknown(self):
        report = probe._inspect(fixture(copy_source=0x20000000,
                                        zero_start=0x11102434, zero_end=0x11102438))
        a = report["targets"][0]
        self.assertFalse(a["copy_overlap_file_mapped"])
        self.assertEqual(a["known_bytes_after_shown_loops"], 4)
        self.assertEqual(a["status"], "partial_after_shown_loops")
        self.assertIsNone(a["value_digest_after_shown_loops"])

    def test_key_and_thumb_load_candidates_are_not_verified_xrefs(self):
        image = fixture()
        name = b"enable_r22_packets\0"
        image[0x9000:0x9000 + len(name)] = name
        longer = b"not_enable_r22_packets\0"
        image[0x9100:0x9100 + len(longer)] = longer
        struct.pack_into("<I", image, 0xA020, probe.STATIC_BASE + 0x9000)
        struct.pack_into("<H", image, 0xA000, 0x4807)  # 0xa004 + 7*4
        struct.pack_into("<HH", image, 0xA010, 0xF8DF, 0x000C)
        struct.pack_into("<HH", image, 0xA030, 0xF85F, 0x0014)
        row = probe._inspect(image)["configuration_key_candidates"][0]
        self.assertEqual(len(row["string_candidates"]), 1)
        candidate = row["string_candidates"][0]
        self.assertEqual(candidate["raw_pointer_offsets"], ["0xa020"])
        self.assertEqual(candidate["literal_load_candidates"], ["0xa000", "0xa010", "0xa030"])
        self.assertFalse(candidate["executable_xrefs_verified"])
        self.assertFalse(row["runtime_field_mapping_verified"])

    def test_hash_and_instruction_guards(self):
        image = bytes(fixture())
        with self.assertRaises(ValueError):
            probe.inspect_reference_startup(image)
        with patch.object(probe, "REFERENCE_SHA256", hashlib.sha256(image).hexdigest()):
            self.assertEqual(probe.inspect_reference_startup(image)["image_sha256"], hashlib.sha256(image).hexdigest())
        changed = bytearray(image)
        changed[probe.RESET_OFFSET] ^= 1
        with self.assertRaises(ValueError):
            probe._inspect(changed)
        with self.assertRaises(ValueError):
            probe._inspect(fixture(copy_end=0x11102434))


if __name__ == "__main__":
    unittest.main()
