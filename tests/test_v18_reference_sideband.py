import json
import struct
import unittest

from whoop.accuracy.v18_reference_sideband import (
    NIBBLE_COUNT, ReferenceSidebandAudit, inspect_reference_block,
)


def block(*, zero_tail=True):
    words = [0x012345, 0x812345, 0x800000] + [0x112233] * 71
    words.append(0 if zero_tail else 1)
    return b"abcde" + b"".join(word.to_bytes(3, "little") for word in words)


def inner(data, position, *, start=100, start_index=0xFFFFFF80,
          subsecond=7, marker=None):
    raw = bytearray(112)
    raw[:2] = b"\x2f\x12"
    struct.pack_into("<IIH", raw, 3, (start_index + position) & 0xFFFFFFFF,
                     start + position, subsecond)
    # Preserve unrelated bit 4 and state bits 5..6 in the fixture.
    raw[27] = 0x70 | ((data[position // 2] >> (4 * (position % 2))) & 15)
    if position == 0 if marker is None else marker:
        raw[27] |= 0x80
    return bytes(raw)


class ReferenceSidebandTests(unittest.TestCase):
    def test_complete_candidate_preserves_signed_magnitude_and_wrap(self):
        data = block()
        audit = ReferenceSidebandAudit()
        result = None
        for pos in range(NIBBLE_COUNT):
            self.assertIsNone(audit.observe(b"\x2f\x14" + bytes(20)))
            result = audit.observe(inner(data, pos))
            if pos < NIBBLE_COUNT - 1:
                self.assertIsNone(result)
        self.assertEqual(result, inspect_reference_block(data))
        self.assertEqual(result.prefix, b"abcde")
        self.assertEqual(result.raw_words[:3], (0x012345, 0x812345, 0x800000))
        self.assertEqual(result.signed_magnitude_codes[:3], (0x012345, -0x012345, 0))
        self.assertEqual(len(result.raw_words), 75)
        self.assertTrue(result.reference_zero_tail)
        summary = audit.summary()
        self.assertEqual(summary["complete_230_byte_candidates"], 1)
        self.assertEqual(summary["reference_zero_tail_matches"], 1)
        self.assertEqual(summary["pending_candidate_nibbles"], 0)
        self.assertFalse(summary["capture_firmware_equivalence_verified"])
        self.assertNotIn("abcde", json.dumps(summary))

    def test_no_marker_gap_duplicate_and_changed_subsecond_never_complete(self):
        data = block()
        for positions in (range(1, 460), [*range(100), *range(101, 460)],
                          [0, 1, 1, *range(2, 460)]):
            audit = ReferenceSidebandAudit()
            for pos in positions:
                self.assertIsNone(audit.observe(inner(data, pos)))
            self.assertEqual(audit.completed, 0)
        audit = ReferenceSidebandAudit()
        for pos in range(460):
            self.assertIsNone(audit.observe(inner(data, pos, subsecond=8 if pos == 30 else 7)))
        self.assertEqual(audit.interruptions["identity_discontinuity"], 1)

    def test_early_marker_restarts_and_nonzero_tail_remains_diagnostic(self):
        data = block(zero_tail=False)
        audit = ReferenceSidebandAudit()
        audit.observe(inner(data, 0))
        audit.observe(inner(data, 1))
        for pos in range(460):
            result = audit.observe(inner(data, pos, start=102, start_index=0xFFFFFF82))
        self.assertFalse(result.reference_zero_tail)
        self.assertEqual(audit.interruptions["early_marker"], 1)
        self.assertEqual(audit.completed, 1)
        self.assertEqual(audit.zero_tail_matches, 0)
        self.assertEqual(audit.nonzero_tail, 1)

    def test_invalid_shape_time_and_explicit_boundary(self):
        data = block()
        audit = ReferenceSidebandAudit()
        audit.observe(inner(data, 0))
        audit.observe(inner(data, 1)[:-1])
        self.assertEqual(audit.interruptions["malformed_r18"], 1)
        audit.observe(inner(data, 0))
        audit.observe(inner(data, 1, subsecond=32768))
        self.assertEqual(audit.interruptions["invalid_time"], 1)
        audit.observe(inner(data, 0))
        audit.interrupt("transport")
        for pos in range(1, 460):
            self.assertIsNone(audit.observe(inner(data, pos)))
        self.assertEqual(audit.interruptions["transport"], 1)
        self.assertEqual(audit.completed, 0)
        self.assertIsNone(inspect_reference_block(data[:-1]))
        self.assertIsNone(inspect_reference_block(data + b"x"))


if __name__ == "__main__":
    unittest.main()
