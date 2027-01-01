"""Synthetic regression checks. No personal captures or firmware needed."""
import io
import json
import struct
import unittest
import zipfile
import zlib

from tools.research.replay_v18_gait import Sample, audit, candidate_spm, parse, replay
from tools.research.verify_maverick_gait import FLASH_BIAS, literal, payload, reference, target


def row(t, n, code=1, period=200):
    return Sample(t, t, n, code, period)


def block(out, size=5, code=1):
    return out["within_code_blocks"][code][size]


def record():
    return {"header": {"version": 18, "unix": 1, "recordIndex": 3}, "activityClass": 1,
            "stepCadence": 125, "stepCounter": 99}


class FirmwareTests(unittest.TestCase):
    def test_header_requires_size_and_checksum(self):
        body = b"fixture"
        image = struct.pack("<II", zlib.crc32(body), len(body)) + bytes(504) + body
        self.assertEqual(payload(image), body)
        for bad in (image[:10], image + b"x", image[:-1] + b"x"):
            with self.assertRaises(ValueError):
                payload(bad)
        with self.assertRaises(ValueError):
            reference(image)

    def test_branch_kinds_and_reverse_displacement(self):
        self.assertEqual(target(struct.pack("<HH", 0xF000, 0xF802), 0), 8)
        self.assertEqual(target(struct.pack("<HH", 0xF7FF, 0xBFFE), 0, False), 0)
        for second in (0xB802, 0x8000):
            with self.assertRaises(ValueError):
                target(struct.pack("<HH", 0xF000, second), 0)

    def test_aligned_literal_requires_mapped_address_and_register(self):
        fixture = struct.pack("<HHI", 0, 0x4900, FLASH_BIAS + 6)
        self.assertEqual(literal(fixture, 2, 1), 6)
        with self.assertRaises(ValueError):
            literal(fixture, 2, 0)
        with self.assertRaises(ValueError):
            literal(fixture[:4] + bytes(4), 2, 1)


class ReplayTests(unittest.TestCase):
    def test_period_units(self):
        self.assertEqual(candidate_spm(100), 120)
        self.assertEqual(candidate_spm(150), 80)
        for value in (None, True, 0, -1, 256, 1.5):
            self.assertIsNone(candidate_spm(value))

    def test_held_nonzero_period_does_not_imply_gait(self):
        out = replay([[row(i, 1, 0, 100) for i in range(101)]])
        self.assertEqual(out["longest_flat_unknown_same_nonzero_period_s"], 100)
        self.assertEqual(out["pair_counts"]["flat_unknown_same_nonzero_period"], 100)
        self.assertEqual(block(out)["windows"], 0)
        self.assertFalse(out["sport_assignment"])

    def test_discontinuities_split_flat_runs(self):
        seq = [row(1, 8, 0), row(2, 8, 0), row(5, 8, 0), row(6, 8, 0),
               Sample(7, 8, 8, 0, 200)]
        out = replay([seq])
        self.assertEqual(out["longest_flat_unknown_same_nonzero_period_s"], 1)
        self.assertEqual(out["pair_counts"]["discontinuities"], 2)

    def test_equal_length_nonoverlapping_windows_keep_zero_deltas(self):
        seq = [row(i, 2 * (i // 2)) for i in range(11)]
        out = replay([seq])
        self.assertEqual(block(out)["windows"], 2)
        self.assertEqual(block(out)["counter_step_sum"], 10)
        self.assertEqual(block(out)["period_mae_steps_per_window"], 1)
        self.assertEqual(block(out, 10)["period_mae_steps_per_window"], 0)
        self.assertEqual(block(out, 10)["period_closer"], 1)

    def test_counter_reset_and_missing_cadence_break_windows(self):
        for middle in (row(3, 0), row(3, 3, period=0), row(3, 3, 255), row(3, 3, 2)):
            seq = [row(i, i) for i in range(7)]
            seq[3] = middle
            self.assertEqual(block(replay([seq]))["windows"], 0)

    def test_file_boundaries_and_unknown_codes_preserved(self):
        out = replay([[row(i, i) for i in range(4)], [row(i, i) for i in range(4, 8)],
                      [row(8, 8, 255)]])
        self.assertEqual(out["raw_class_counts"][255], 1)
        self.assertEqual(block(out)["windows"], 0)
        self.assertIsNone(out["period_medians_by_code"][2])

    def test_comparison_can_favor_raw(self):
        out = replay([[row(i, 3 * i, 2, 180) for i in range(6)]])
        self.assertEqual(block(out, code=2)["raw_closer"], 1)
        self.assertEqual(block(out)["windows"], 0)

    def test_bad_revision_and_malformed_values(self):
        obj = record()
        obj["header"]["version"] = 21
        for bad in (obj, None, {}, {**record(), "stepCadence": True},
                    {**record(), "activityClass": 256}, {**record(), "stepCounter": -1}):
            with self.assertRaises(ValueError):
                parse(bad)

    def test_only_v18_members_and_no_headers_in_output(self):
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as z:
            z.writestr("v18/a.jsonl", json.dumps(record()))
            z.writestr("checkpoints/ignored.jsonl", "malformed")
        out = audit(buf)
        self.assertEqual(out["rows"], 1)
        for private in ("unix", "recordIndex", "a.jsonl"):
            self.assertNotIn(private, json.dumps(out))

    def test_empty_input_rejected(self):
        for empty in ([], [[]]):
            with self.assertRaises(ValueError):
                replay(empty)
