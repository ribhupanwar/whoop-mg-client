import hashlib
import struct
import unittest
from unittest.mock import patch

from whoop import research_pip_startup as startup
from whoop import research_r22_batch as batch


def encode_bl(address, target):
    delta = (target - address - 4) & ((1 << 25) - 1)
    sign, i1, i2 = (delta >> 24) & 1, (delta >> 23) & 1, (delta >> 22) & 1
    j1, j2 = 1 ^ i1 ^ sign, 1 ^ i2 ^ sign
    return (0xF000 | sign << 10 | ((delta >> 12) & 0x3FF),
            0xD000 | j1 << 13 | j2 << 11 | ((delta >> 1) & 0x7FF))


class R22BatchTests(unittest.TestCase):
    def test_direct_calls_and_adjacent_candidates(self):
        image = bytearray(0x80000)
        # Independently observed call encodings from the two publication writers.
        image[0x4CC48:0x4CC50] = bytes.fromhex("012002f0d7f884f8")
        image[0x4CC52:0x4CC58] = bytes.fromhex("0a2002f0d2f8")
        # Synthetic ID 7 in both the narrow and wide immediate forms.
        struct.pack_into("<HHH", image, 0x100, 0x2007, *encode_bl(0x102, 0x68580))
        struct.pack_into("<HHHH", image, 0x200, 0xF240, 0x0107, *encode_bl(0x204, 0x7AAB0))
        struct.pack_into("<H", image, 0x4EDFA, 0xE7FF)  # branch to 0x4edfc
        rows = {r["target_file_offset"]: r for r in batch._resolver_census(image)["targets"]}
        self.assertEqual(rows["0x4edfc"]["direct_encoding_count"], 3)
        self.assertEqual(rows["0x4edfc"]["matches"][0]["adjacent_id_candidates"][0]["candidate_id"], 1)
        self.assertEqual(rows["0x4edfc"]["matches"][1]["adjacent_id_candidates"][0]["candidate_id"], 10)
        self.assertEqual(rows["0x68580"]["adjacent_id7_candidate_count"], 1)
        self.assertEqual(rows["0x7aab0"]["adjacent_id7_candidate_count"], 1)
        self.assertEqual(rows["0x7aab0"]["matches"][0]["adjacent_id_candidates"][0]["form"], "movw_imm16")
        self.assertIsNone(rows["0x7aafc"]["adjacent_id7_candidate_count"])

    def test_caps_and_no_negative_claim(self):
        image = bytearray(1024)
        for i in range(0, 4 * (batch.LIMIT + 1), 4):
            struct.pack_into("<HH", image, i, *encode_bl(i, 0x4EDFC))
        report = batch._resolver_census(image)
        row = next(r for r in report["targets"] if r["target_file_offset"] == "0x4edfc")
        self.assertEqual(row["direct_encoding_count"], batch.LIMIT + 1)
        self.assertEqual(len(row["matches"]), batch.LIMIT)
        self.assertTrue(row["truncated"])
        self.assertFalse(report["v8_consumer_verified"])
        self.assertFalse(report["argument_flow_verified"])

    def test_wrong_image_rejected_before_probes(self):
        with patch.object(batch, "_model_probes") as probe, patch.object(batch, "_resolver_census") as census:
            with self.assertRaises(ValueError):
                batch.run_reference_batch(b"invalid")
            probe.assert_not_called()
            census.assert_not_called()

    def test_batch_composition_and_error_isolation(self):
        image = bytearray(startup.REFERENCE_SIZE)
        struct.pack_into("<I", image, 0x204, startup.STATIC_BASE + startup.RESET_OFFSET + 1)
        image[startup.RESET_OFFSET:startup.RESET_OFFSET + len(startup.RESET_PREFIX)] = startup.RESET_PREFIX
        struct.pack_into("<II", image, 0x1520, 0xE000ED08, startup.STATIC_BASE + 0x200)
        struct.pack_into("<IIIII", image, 0x152C, 0x1E7424, 0x10060000,
                         0x1006950C, 0x10069510, 0x10121B5C)
        for off, word in startup.SCRATCH_LITERALS:
            image[off:off + 4] = word
        image = bytes(image)
        with patch.object(startup, "REFERENCE_SHA256", hashlib.sha256(image).hexdigest()), \
             patch.object(batch, "_resolver_census", return_value={"fixture": True}), \
             patch.object(batch, "_model_probes", return_value={"synthetic": True}) as probe:
            report = batch.run_reference_batch(image)
            self.assertEqual(report["pip_synthetic_probes"], {"status": "completed", "report": {"synthetic": True}})
            self.assertEqual(report["startup_and_existing_candidates"]["targets"][0]["known_bytes_after_shown_loops"], 384)
            probe.assert_called_once_with(image)
            probe.side_effect = ValueError("candidate numerical failure")
            report = batch.run_reference_batch(image)
            self.assertEqual(report["pip_synthetic_probes"], {"status": "probe_failed", "error_type": "ValueError"})
            self.assertTrue(report["resolver_census"]["fixture"])
            self.assertFalse(report["bit_exact_inference_verified"])


if __name__ == "__main__":
    unittest.main()
