import struct
import tempfile
import unittest
from pathlib import Path

from tools.firmware_dispatch_batch import (
    CHECKSUM_CONTROLS, CHECKSUM_TARGET, checksum_call_census, load_pinned_image,
    ADDITIONAL_CHECKSUM_CONTEXTS, REVISION_CONTEXT_REVIEWS, review_pinned_candidates,
)


def branch_encoding(pos, target, tail=False):
    delta = (target - pos - 4) & ((1 << 25) - 1)
    s, i1, i2 = (delta >> 24) & 1, (delta >> 23) & 1, (delta >> 22) & 1
    first = 0xF000 | (s << 10) | ((delta >> 12) & 0x3FF)
    second = (0x9000 if tail else 0xD000) | ((1 ^ i1 ^ s) << 13) | ((1 ^ i2 ^ s) << 11) | ((delta >> 1) & 0x7FF)
    return struct.pack('<HH', first, second)


class ChecksumCallCensusTests(unittest.TestCase):
    def test_all_observed_direct_fragments(self):
        data = bytearray(0x50400)
        for pos, (_, encoded) in CHECKSUM_CONTROLS.items():
            data[pos:pos + 4] = bytes.fromhex(encoded)
        report = checksum_call_census(data, limit=1)
        self.assertEqual(report['total_candidate_calls'], 12)
        self.assertTrue(report['all_known_controls_matched'])
        self.assertEqual(report['unclassified_candidate_count'], 0)
        self.assertFalse(report['unclassified_candidates_truncated'])

    def test_unknown_candidates_and_cap(self):
        data = bytearray(0x21000)
        for pos, tail in ((0x100, False), (0x20000, False), (0x20004, True)):
            data[pos:pos + 4] = branch_encoding(pos, CHECKSUM_TARGET, tail)
        report = checksum_call_census(data, limit=2)
        self.assertEqual(report['total_candidate_calls'], 3)
        self.assertEqual(report['unclassified_candidate_count'], 3)
        self.assertTrue(report['unclassified_candidates_truncated'])
        self.assertEqual([r['file_offset'] for r in report['unclassified_candidates']], ['0x100', '0x20000'])
        self.assertFalse(report['all_known_controls_matched'])
        self.assertEqual(checksum_call_census(data)['unclassified_candidates'][2]['kind'], 'b.w')

    def test_changed_control_is_not_silently_excluded(self):
        pos = 0x30A2E
        data = bytearray(pos + 4)
        data[pos:pos + 4] = branch_encoding(pos, CHECKSUM_TARGET, tail=True)
        report = checksum_call_census(data)
        self.assertEqual(report['unclassified_candidate_count'], 1)
        self.assertTrue(report['unclassified_candidates'][0]['at_control_offset_with_different_encoding'])
        self.assertFalse(report['known_controls'][hex(pos)]['matched'])

    def test_wrong_target_short_input_and_limits(self):
        self.assertEqual(checksum_call_census(branch_encoding(0, CHECKSUM_TARGET + 2))['total_candidate_calls'], 0)
        self.assertEqual(checksum_call_census(b'\x00\xf0\x00')['total_candidate_calls'], 0)
        for bad in (0, 129, True):
            with self.assertRaises(ValueError):
                checksum_call_census(b'', limit=bad)

    def test_reviewed_contexts_keep_raw_candidate_counts(self):
        data = bytearray(0x9BA00)
        groups = {}
        for (group, offset), evidence in REVISION_CONTEXT_REVIEWS.items():
            start = evidence["context_offset"]
            context = bytes.fromhex(evidence["context_hex"])
            data[start:start+len(context)] = context
            for pos, encoded in evidence.get("additional_contexts", ()):
                fragment = bytes.fromhex(encoded)
                data[pos:pos+len(fragment)] = fragment
            groups[group] = {"total": 1, "truncated": False, "candidates": [{
                "store_file_offset": hex(offset),
                "constant_file_offset": hex(evidence["constant_offset"]),
            }]}
        for pos, (encoded, _, _) in ADDITIONAL_CHECKSUM_CONTEXTS.items():
            data[pos:pos+4] = bytes.fromhex(encoded)
        checksum = checksum_call_census(data)
        report = review_pinned_candidates(data, {"groups": groups}, checksum)
        self.assertEqual(checksum["unclassified_candidate_count"], 7)
        self.assertEqual(report["reviewed_additional_checksum_calls"], 7)
        self.assertEqual(report["rejected_revision_candidates"], 3)
        self.assertEqual([x["status"] for x in report["revision_candidates"]],
                         ["rejected_constant_flow", "rejected_overlapping_halfword",
                          "rejected_countdown_state"])
        self.assertFalse(report["serializer_verified"])
        self.assertFalse(report["absence_proven"])
        self.assertEqual(sum(x["total"] for x in groups.values()), 3)

    def test_review_fails_closed_on_context_and_origin_mismatch(self):
        group, offset = "r28_inner", 0x6489C
        evidence = REVISION_CONTEXT_REVIEWS[(group, offset)]
        data = bytearray(0x648B0)
        start = evidence["context_offset"]
        context = bytes.fromhex(evidence["context_hex"])
        data[start:start+len(context)] = context
        candidate = {"store_file_offset": hex(offset),
                     "constant_file_offset": hex(evidence["constant_offset"])}
        revision = {"groups": {group: {"candidates": [candidate]}}}
        checksum = {"unclassified_candidates": []}
        data[start] ^= 1
        result = review_pinned_candidates(data, revision, checksum)
        self.assertEqual(result["revision_candidates"][0]["status"], "unreviewed")
        data[start] ^= 1
        candidate["constant_file_offset"] = "0x64880"
        result = review_pinned_candidates(data, revision, checksum)
        self.assertEqual(result["revision_candidates"][0]["status"], "unreviewed")
        candidate["constant_file_offset"] = hex(evidence["constant_offset"])
        result = review_pinned_candidates(data, revision, checksum)
        self.assertEqual(result["rejected_revision_candidates"], 1)

    def test_countdown_rejection_requires_all_linkage_fragments(self):
        group, offset = "r24_inner", 0x9B5A2
        evidence = REVISION_CONTEXT_REVIEWS[(group, offset)]
        data = bytearray(0x9BA00)
        start = evidence["context_offset"]
        context = bytes.fromhex(evidence["context_hex"])
        data[start:start+len(context)] = context
        revision = {"groups": {group: {"total": 1, "truncated": False, "candidates": [{
            "store_file_offset": hex(offset),
            "constant_file_offset": hex(evidence["constant_offset"]),
        }]}}}
        checksum = {"unclassified_candidates": []}
        self.assertEqual(review_pinned_candidates(data, revision, checksum)["rejected_revision_candidates"], 0)
        for pos, encoded in evidence["additional_contexts"]:
            fragment = bytes.fromhex(encoded)
            data[pos:pos+len(fragment)] = fragment
        result = review_pinned_candidates(data, revision, checksum)
        self.assertEqual(result["revision_candidates"][0]["status"], "rejected_countdown_state")
        self.assertFalse(result["absence_proven"])
        for pos, _ in evidence["additional_contexts"]:
            data[pos] ^= 1
            result = review_pinned_candidates(data, revision, checksum)
            self.assertEqual(result["revision_candidates"][0]["status"], "unreviewed")
            data[pos] ^= 1
        self.assertEqual(revision["groups"][group]["total"], 1)

    def test_wrong_pinned_image(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'wrong.bin'
            path.write_bytes(b'\x00' * 1734960)
            with self.assertRaises(ValueError):
                load_pinned_image(path)


if __name__ == '__main__':
    unittest.main()
