"""Tests for whoop.history_columnar_codec (SCOL0001 round-trip, anomalies, corruption)."""

from __future__ import annotations

import json
import unittest

from whoop.history_columnar_codec import HEADER, MAGIC, decode_block, encode_block


class HistoryColumnarCodecTests(unittest.TestCase):
    def test_round_trip_with_interleaved_record_index_and_duplicates(self) -> None:
        rows = []
        for i in range(40):
            u = 1_794_849_393 + i
            # Simulate interleaved subsecQ15 streams with -8,330,354 jump
            sub = 10485 if i % 2 == 0 else 27852
            ridx = (32_428_648 + i) if sub == 10485 else (24_098_294 + i)
            obj = {
                "header": {"version": 18, "flags": 128, "recordIndex": ridx, "unix": u, "subsecQ15": sub},
                "heartRate": 70 + (i % 5),
                "dynamicAccelG": 0.0081,
                "sleepState": 2,
                "rrIntervalsMS": [850, 860] if i % 3 == 0 else [],
            }
            rows.append((u, json.dumps(obj, separators=(",", ":"), sort_keys=True).encode("utf-8")))

        block = encode_block(rows, level=6)
        self.assertTrue(block.startswith(MAGIC))
        restored = decode_block(block)
        self.assertEqual(restored, rows)

    def test_raw_b64_fallback_preserves_arbitrary_bytes(self) -> None:
        rows = [
            (1_795_000_000, b'{"z":1,"a":2}'),  # non-sorted keys -> triggers raw_b64 fallback
            (1_795_000_001, b"\x00\x01\xffbinary"),
        ]
        block = encode_block(rows, level=1)
        self.assertEqual(decode_block(block), rows)

    def test_rejects_corrupted_header_or_truncated_block(self) -> None:
        rows = [(1_795_000_000, b'{"a":1}')]
        block = bytearray(encode_block(rows))
        with self.assertRaisesRegex(ValueError, "truncated"):
            decode_block(bytes(block[:10]))
        bad_magic = bytearray(block)
        bad_magic[0:4] = b"XXXX"
        with self.assertRaisesRegex(ValueError, "magic"):
            decode_block(bytes(bad_magic))
        with self.assertRaisesRegex(ValueError, "length mismatch"):
            decode_block(bytes(block[:-1]))

    def test_golden_fixture_round_trip_with_negative_zero_ex(self) -> None:
        import base64
        from pathlib import Path

        fixture = json.loads(Path("tests/fixtures/scol0001_golden.json").read_text(encoding="utf-8"))
        block = base64.b64decode(fixture["block_b64"])
        expected = [(r["unix"], base64.b64decode(r["payload_b64"])) for r in fixture["rows"]]
        restored = decode_block(block)
        self.assertEqual(restored, expected)
        # Ensure negative zero byte sequence survived exactly
        self.assertIn(b'"gravityYG":-0', restored[1][1])


if __name__ == "__main__":
    unittest.main()
