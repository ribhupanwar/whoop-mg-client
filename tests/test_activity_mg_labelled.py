"""Private offline MG validation contract tests using synthetic R21 frames."""

from copy import deepcopy
import json
from pathlib import Path
import struct
import tempfile
import unittest

from tests.test_activity_mg_capture import imu, records
from tools.activity_episode_metrics import score_episode_streams
from tools.benchmark_activity_mg_labelled import (
    CLOCK, FORMAT, annotate_windows, evaluate, validate_manifest, write_private_windows,
)

LABELS = ("cycling", "elliptical", "rowing", "stepper", "rest")


def manifest(captures):
    return {"format": FORMAT, "clock": CLOCK, "annotation_source": "independent", "captures": captures}


def capture_entry(split, person, path, annotations):
    return {"split": split, "participant": person, "capture": path, "annotations": annotations}


def blocks_for_clip(count, start_index, label):
    for i in range(count):
        frame = bytearray(imu(start_index + i))
        frequency = LABELS.index(label) + 1
        for axis, offset in enumerate((20, 220, 420, 632, 832, 1032)):
            values = [200 + (axis + 1) * 25 * ((position * frequency) % 17 - 8)
                      for position in range(100)]
            struct.pack_into("<100h", frame, offset, *values)
        yield bytes(frame)


def write_capture(root, split, start_index, windows):
    path = root / f"{split}.jsonl"
    annotations = []
    offset = 0
    with path.open("w", encoding="utf-8") as handle:
        for label, count in windows:
            for inner in blocks_for_clip(count * 10, start_index + offset, label):
                for row in records(inner):
                    handle.write(json.dumps(row) + "\n")
            annotations.append({"start_ms": offset * 1000, "end_ms": (offset + count * 10) * 1000, "label": label})
            offset += count * 10
    return capture_entry(split, f"private-{split}", path.name, annotations)


class LabelledMGBenchmarkTests(unittest.TestCase):
    def test_participant_overlap_and_invalid_intervals_fail_early(self):
        row = capture_entry("training", "person", "train.jsonl", [
            {"start_ms": 0, "end_ms": 1000, "label": "rest"},
        ])
        with self.assertRaisesRegex(ValueError, "more than one split"):
            validate_manifest(manifest([row, {**row, "split": "test"}]))
        bad = {**row, "annotations": row["annotations"] * 2}
        with self.assertRaisesRegex(ValueError, "overlapping"):
            validate_manifest(manifest([bad]))

    def test_recordings_are_windowed_before_annotation_join(self):
        blocks = [imu(i, gyro=0 if i == 0 else 100) for i in range(11)]
        blocks += [blocks[-1]] + [imu(i) for i in range(11, 21)] + [imu(i) for i in range(23, 33)]
        labelled = [{"start_ms": 1000, "end_ms": 11000, "label": "elliptical"},
                    {"start_ms": 11000, "end_ms": 20000, "label": "rest"}]
        timeline = annotate_windows(blocks, labelled, 1)
        without_labels = annotate_windows(blocks, [], 1)
        self.assertEqual([row.motion.label for row in timeline], ["elliptical", "unknown", "unknown"])
        self.assertEqual([row.joins_previous for row in timeline], [False, True, False])
        self.assertEqual([row.motion.features for row in timeline],
                         [row.motion.features for row in without_labels])

    def test_duplicate_motion_across_repacked_captures_fails(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            first = write_capture(root, "training", 100, [("cycling", 1)])
            duplicate = write_capture(root, "test", 100, [("cycling", 1)])
            with self.assertRaisesRegex(ValueError, "frames appear in more than one capture"):
                evaluate(manifest([first, duplicate]), root, qualify_only=True)

    def test_synthetic_manifest_reaches_scoring_and_suppresses_private_identifiers(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            rows = [write_capture(root, split, index, [(label, n) for label in LABELS])
                    for split, index, n in (("training", 100, 5), ("calibration", 1000, 3), ("test", 2000, 1))]
            result = evaluate(manifest(rows), root)
            self.assertTrue(result["research_replay_ready"])
            self.assertEqual(result["test"]["complete_windows"], 5)
            baseline = result["test"]["pooled"]["v2_refit"]
            self.assertEqual(baseline["target"], 3)
            self.assertEqual(baseline["non_target"], 2)
            self.assertEqual(set(baseline["confusion"]), set(LABELS))
            self.assertNotIn("private-", json.dumps(result))
            self.assertNotIn(".jsonl", json.dumps(result))
            incomplete = deepcopy(rows)
            incomplete[-1]["annotations"].pop()
            withheld = evaluate(manifest(incomplete), root)
            self.assertFalse(withheld["research_replay_ready"])
            self.assertEqual(withheld["coverage"]["test"]["windows"]["unscored"], 1)
            self.assertNotIn("test", withheld)

    def test_private_windows_preserve_canonical_whole_interval_ground_truth(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            entry = write_capture(root, "test", 2000, [("cycling", 6)])
            entry["annotations"] = [
                {"start_ms": 0, "end_ms": 25000, "label": "cycling"},
                {"start_ms": 25000, "end_ms": 60000, "label": "rowing"},
            ]
            private = []
            result = evaluate(manifest([entry]), root, qualify_only=True, export_sessions=private)
            self.assertNotIn("test", result)
            rows = private[0]["windows"]
            self.assertEqual([row["label"] for row in rows], ["cycling", "cycling", None, "rowing", "rowing", "rowing"])
            self.assertEqual([row["start_q15"] for row in rows], [i * 10 * 32768 for i in range(6)])
            self.assertTrue(all(row["end_q15"] - row["start_q15"] == 10 * 32768 for row in rows))
            self.assertTrue(all(len(row["vector"]) == 32 for row in rows))
            self.assertEqual(result["coverage"]["test"]["windows"], {"cycling": 2, "rowing": 3, "unscored": 1})
            path = root / "private-windows.json"
            write_private_windows(path, private)
            self.assertEqual(json.loads(path.read_text())["sessions"][0]["participant"], 0)
            with self.assertRaises(FileExistsError):
                write_private_windows(path, private)
            with self.assertRaisesRegex(ValueError, "qualification-only"):
                evaluate(manifest([entry]), root, export_sessions=[])

    def test_episode_edge_units_use_the_r21_window_duration(self):
        rows = [(False, "unknown", "unknown"),
                (True, "elliptical", "unknown"),
                (True, "elliptical", "elliptical"),
                (True, "unknown", "unknown")]
        result = score_episode_streams([rows], window_seconds=10)
        self.assertEqual(result["elliptical"]["start_error"]["median_signed_seconds"], 10)


if __name__ == "__main__":
    unittest.main()
