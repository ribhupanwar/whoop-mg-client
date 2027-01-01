"""Tests for whoop.multipart_backup_archive (splits past entry/size limits, corruption, atomic restore)."""

from __future__ import annotations

import shutil
import tempfile
import unittest
from pathlib import Path

from whoop.multipart_backup_archive import (
    MANIFEST_NAME,
    create_multipart_archive,
    plan_parts,
    restore_multipart_archive,
    verify_multipart_archive,
)


class MultipartBackupArchiveTests(unittest.TestCase):
    def test_splits_by_entry_count_and_byte_budget_and_restores_exact(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "src"
            arch = Path(tmp) / "arch"
            dst = Path(tmp) / "restored"
            (src / "chunks" / "aa").mkdir(parents=True)
            originals: dict[str, bytes] = {}
            for i in range(7):
                rel = f"chunks/aa/chunk_{i:02d}.bin"
                data = bytes([i % 256]) * 400
                (src / rel).write_bytes(data)
                originals[rel] = data

            # Force multiple classic-ZIP parts via small part limits
            manifest = create_multipart_archive(
                src, arch, snapshot_id="snap-test-1", max_part_bytes=1000, max_part_entries=3
            )
            self.assertGreaterEqual(manifest["part_count"], 3)
            self.assertEqual(manifest["total_entries"], 7)

            v = verify_multipart_archive(arch)
            self.assertTrue(v["ok"])
            self.assertEqual(v["entries_verified"], 7)

            r = restore_multipart_archive(arch, dst)
            self.assertTrue(r["ok"])
            self.assertEqual(r["restored_entries"], 7)
            for rel, expected in originals.items():
                self.assertEqual((dst / rel).read_bytes(), expected)

    def test_detects_corrupted_part_and_missing_part(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "src"
            arch = Path(tmp) / "arch"
            src.mkdir()
            (src / "a.bin").write_bytes(b"hello" * 20)
            (src / "b.bin").write_bytes(b"world" * 20)

            manifest = create_multipart_archive(
                src, arch, snapshot_id="snap-corrupt", max_part_bytes=150, max_part_entries=1
            )
            p1 = arch / manifest["parts"][0]["filename"]
            buf = bytearray(p1.read_bytes())
            buf[-1] ^= 0xFF
            p1.write_bytes(bytes(buf))

            v = verify_multipart_archive(arch)
            self.assertFalse(v["ok"])
            self.assertIn("part_sha256_mismatch", v["error"])

            with self.assertRaisesRegex(ValueError, "verification failed"):
                restore_multipart_archive(arch, Path(tmp) / "bad_dst")
            self.assertFalse((Path(tmp) / "bad_dst").exists())

            p1.unlink()
            v2 = verify_multipart_archive(arch)
            self.assertFalse(v2["ok"])
            self.assertIn("missing_part", v2["error"])

    def test_plan_parts_rejects_unsafe_paths_and_duplicates(self) -> None:
        with self.assertRaisesRegex(ValueError, "unsafe"):
            plan_parts([("../escape", 10)])
        with self.assertRaisesRegex(ValueError, "duplicate"):
            plan_parts([("a.bin", 10), ("a.bin", 10)])


if __name__ == "__main__":
    unittest.main()
