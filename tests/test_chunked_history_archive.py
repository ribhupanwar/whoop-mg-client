"""Tests for whoop.chunked_history_archive (lossless round-trip, resume, corruption, atomic restore)."""

from __future__ import annotations

import json
import sqlite3
import tempfile
import unittest
from pathlib import Path

from whoop.chunked_history_archive import (
    MANIFEST_NAME,
    SUPPORTED_CODECS,
    archive_sqlite,
    restore_to_sqlite,
    verify_archive,
)


def _make_sample_db(path: Path, n_rows: int = 250, include_backwards_idx: bool = False) -> list[tuple[int, bytes]]:
    con = sqlite3.connect(str(path))
    con.execute("CREATE TABLE history_sample (unix INTEGER NOT NULL, payload BLOB NOT NULL)")
    rows: list[tuple[int, bytes]] = []
    for i in range(n_rows):
        u = 1_795_000_000 + i
        ridx = 1000 + i
        if include_backwards_idx and i in (50, 120):
            ridx = 900  # non-monotonic backward step
        if include_backwards_idx and i == 121:
            ridx = 900  # duplicate recordIndex
        obj = {
            "header": {"version": 18, "flags": 128, "recordIndex": ridx, "unix": u, "subsecQ15": 12345},
            "heartRate": 60 + (i % 15),
            "dynamicAccelG": round(0.005 + (i % 5) * 0.002, 4),
            "skinTempC": 33.4,
            "sleepState": 2 if i < 150 else 0,
            "rrIntervalsMS": [900, 910] if i % 2 == 0 else [],
        }
        payload = json.dumps(obj, separators=(",", ":"), sort_keys=True).encode("utf-8")
        rows.append((u, payload))
    con.executemany("INSERT INTO history_sample (unix, payload) VALUES (?, ?)", rows)
    con.commit()
    con.close()
    return rows


class ChunkedHistoryArchiveTests(unittest.TestCase):
    def test_round_trip_exact_preservation_all_codecs(self) -> None:
        for codec in SUPPORTED_CODECS:
            with self.subTest(codec=codec), tempfile.TemporaryDirectory() as tmp:
                tmp_path = Path(tmp)
                src = tmp_path / "src.sqlite"
                arch = tmp_path / f"arch_{codec}"
                dst = tmp_path / f"dst_{codec}.sqlite"
                original = _make_sample_db(src, n_rows=250, include_backwards_idx=True)

                manifest = archive_sqlite(src, arch, codec=codec, chunk_rows=100, resume=False)
                self.assertTrue(manifest["complete"])
                self.assertEqual(manifest["archived_total_rows"], 250)
                self.assertEqual(len(manifest["chunks"]), 3)
                self.assertEqual(sum(c["idx_backward_steps"] for c in manifest["chunks"]), 2)
                self.assertEqual(sum(c["idx_duplicate_steps"] for c in manifest["chunks"]), 1)

                v = verify_archive(arch)
                self.assertTrue(v["ok"])
                self.assertEqual(v["rows_verified"], 250)

                r = restore_to_sqlite(arch, dst)
                self.assertTrue(r["ok"])
                self.assertEqual(r["restored_rows"], 250)

                con = sqlite3.connect(str(dst))
                restored = [
                    (u, bytes(p))
                    for u, p in con.execute("SELECT unix, payload FROM history_sample ORDER BY unix ASC, rowid ASC")
                ]
                con.close()
                self.assertEqual(restored, original)

    def test_resumable_checkpoint_skips_completed_chunks(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            src = tmp_path / "src.sqlite"
            arch = tmp_path / "arch_resume"
            _make_sample_db(src, n_rows=250)

            m1 = archive_sqlite(src, arch, codec="jsonl_zlib_l1", chunk_rows=100, resume=True)
            self.assertEqual(m1["written_chunks"], 3)
            self.assertEqual(m1["skipped_chunks"], 0)

            m2 = archive_sqlite(src, arch, codec="jsonl_zlib_l1", chunk_rows=100, resume=True)
            self.assertEqual(m2["written_chunks"], 0)
            self.assertEqual(m2["skipped_chunks"], 3)
            self.assertTrue(m2["complete"])

    def test_detects_bitflip_corruption_and_missing_chunk(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            src = tmp_path / "src.sqlite"
            arch = tmp_path / "arch_corrupt"
            _make_sample_db(src, n_rows=200)
            manifest = archive_sqlite(src, arch, codec="jsonl_zlib_l1", chunk_rows=100)

            chunk_path = arch / "chunks" / manifest["chunks"][0]["filename"]
            raw = bytearray(chunk_path.read_bytes())
            raw[-1] ^= 0xFF
            chunk_path.write_bytes(bytes(raw))

            v = verify_archive(arch)
            self.assertFalse(v["ok"])
            self.assertIn("compressed_sha256_mismatch", v["error"])

            with self.assertRaisesRegex(ValueError, "compressed checksum mismatch"):
                restore_to_sqlite(arch, tmp_path / "bad_restore.sqlite")
            self.assertFalse((tmp_path / "bad_restore.sqlite").exists())

            chunk_path.unlink()
            v2 = verify_archive(arch)
            self.assertFalse(v2["ok"])
            self.assertIn("missing_chunk", v2["error"])

    def test_atomic_restore_refuses_overwrite_and_recovers_incomplete_manifest(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            src = tmp_path / "src.sqlite"
            arch = tmp_path / "arch_atomic"
            dst = tmp_path / "existing.sqlite"
            _make_sample_db(src, n_rows=150)
            dst.write_bytes(b"keep-me")

            archive_sqlite(src, arch, codec="jsonl_zlib_l1", chunk_rows=100)
            with self.assertRaises(FileExistsError):
                restore_to_sqlite(arch, dst, overwrite=False)
            self.assertEqual(dst.read_bytes(), b"keep-me")

            mp = arch / MANIFEST_NAME
            m = json.loads(mp.read_text(encoding="utf-8"))
            m["complete"] = False
            mp.write_text(json.dumps(m), encoding="utf-8")
            self.assertFalse(verify_archive(arch)["ok"])

            m_done = archive_sqlite(src, arch, codec="jsonl_zlib_l1", chunk_rows=100, resume=True)
            self.assertTrue(m_done["complete"])
            self.assertEqual(m_done["skipped_chunks"], 2)
            self.assertTrue(verify_archive(arch)["ok"])


if __name__ == "__main__":
    unittest.main()
