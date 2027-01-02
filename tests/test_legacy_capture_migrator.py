"""Tests for whoop.legacy_capture_migrator (lossless JSONL -> STRAPCAP migration)."""

from __future__ import annotations

import json
import tempfile
import unittest
from pathlib import Path

from tools.capture_reader import iter_inner_frames
from whoop import compact_capture as cc
from whoop.framing import build_frame
from whoop.legacy_capture_migrator import migrate_jsonl_to_strapcap


class LegacyCaptureMigratorTests(unittest.TestCase):
    def test_migrates_chunks_frames_and_markers_losslessly_and_preserves_original_by_default(self) -> None:
        raw = bytes((0x2F, 18, 0, 0)) + bytes(range(64))
        wire = build_frame(raw)
        ch = "fd4b0003-cce1-4033-93ce-002d5875f58a"
        lines = [
            json.dumps({"chunk": wire[:11].hex(), "uuid": ch, "t": 0.0435}),
            json.dumps({"chunk": wire[11:].hex(), "uuid": ch, "t": 0.0500}),
            json.dumps({"frame": {"opcode": 14, "seq": 197, "inner": raw.hex(), "t": 0.0500, "uuid": ch}}),
            json.dumps({"event": "sync_complete", "t": 1.25}),
        ]
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "legacy.jsonl"
            dst = Path(tmp) / "legacy.strapcap"
            src.write_text("\n".join(lines) + "\n", encoding="utf-8")

            res = migrate_jsonl_to_strapcap(src, dst)
            self.assertTrue(res["ok"])
            self.assertEqual(res["records"], 4)
            self.assertFalse(res["original_deleted"])
            self.assertTrue(src.exists())
            self.assertTrue(dst.exists())

            recs = list(cc.records(dst, strict=True))
            self.assertEqual([r[0] for r in recs], [cc.CHUNK, cc.CHUNK, cc.FRAME, cc.MARKER])
            self.assertEqual(list(iter_inner_frames(dst)), list(iter_inner_frames(src)))
            self.assertEqual(list(iter_inner_frames(dst)), [raw])

    def test_refuses_overwrite_unless_requested_and_deletes_only_after_verify(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "cap.jsonl"
            dst = Path(tmp) / "cap.strapcap"
            src.write_text(json.dumps({"chunk": "aa01", "uuid": "u", "t": 0.1}) + "\n", encoding="utf-8")
            dst.write_bytes(b"existing")
            with self.assertRaises(FileExistsError):
                migrate_jsonl_to_strapcap(src, dst, overwrite=False)
            self.assertEqual(dst.read_bytes(), b"existing")

            res = migrate_jsonl_to_strapcap(src, dst, delete_original=True, overwrite=True)
            self.assertTrue(res["original_deleted"])
            self.assertFalse(src.exists())
            self.assertTrue(dst.exists())


if __name__ == "__main__":
    unittest.main()
