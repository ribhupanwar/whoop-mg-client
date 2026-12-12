"""Corpus inventory counts are separate from protocol CRC and decode coverage."""
from contextlib import redirect_stderr, redirect_stdout
import io
import json
from pathlib import Path
import tempfile
import unittest

from tools.full_corpus_replay import discover, main
from whoop import compact_capture
from whoop.framing import build_frame


class CorpusCoverageTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.channel = "fd4b0005-cce1-4033-93ce-002d5875f58a"
        self.raw = bytes((0x2F, 18, 0, 0)) + bytes(108)
        self.wire = build_frame(self.raw)
        self.out = self.root / "report.json"

    def legacy(self):
        path = self.root / "legacy.jsonl"
        path.write_text(json.dumps({"uuid": self.channel, "chunk": self.wire.hex()}) + "\n",
                        encoding="utf-8")
        return path

    def compact(self, tail=b""):
        path = self.root / "latest.strapcap"
        entry = compact_capture.encode_record(compact_capture.CHUNK, self.channel, 1, self.wire)
        path.write_bytes(compact_capture.MAGIC + entry + tail)
        return path

    def run_census(self, jsonl, compact):
        with redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
            status = main(["--capture-root", str(self.root), "--out", str(self.out),
                           "--expected-jsonl-count", str(jsonl),
                           "--expected-compact-count", str(compact)])
        return status, json.loads(self.out.read_text(encoding="utf-8"))

    def test_both_formats_and_overlapping_roots(self):
        legacy = self.legacy()
        compact = self.compact()
        empty = self.root / "empty.jsonl"
        empty.touch()
        self.assertEqual(discover([str(self.root), str(legacy), str(compact), str(empty)],
                                  recursive=True, limit=None),
                         sorted([legacy.resolve(), compact.resolve()]))
        code, report = self.run_census(1, 1)
        self.assertEqual(code, 0)
        coverage = report["capture_coverage"]
        self.assertEqual(coverage["selected_by_format"], {".jsonl": 1, ".strapcap": 1})
        self.assertEqual(coverage["replayed_by_format"], coverage["selected_by_format"])
        self.assertEqual(coverage["compact_integrity_checked"], 1)
        self.assertEqual(coverage["inventory_status"], "matched")
        self.assertEqual(coverage["selected_file_status"], "replayed")
        self.assertEqual(report["wire_accounting"]["packet_types"]["0x2F"]["wire_crc_verified"], 2)

    def test_missing_binary_files_are_not_reported_as_complete(self):
        self.legacy()
        code, report = self.run_census(1, 1)
        self.assertEqual(code, 2)
        coverage = report["capture_coverage"]
        self.assertEqual(coverage["inventory_status"], "mismatch")
        self.assertEqual(coverage["expectation_mismatches"],
                         {".strapcap": {"expected": 1, "selected": 0}})

    def test_torn_tail_preserves_recoverable_counts_but_fails_audit(self):
        entry = compact_capture.encode_record(compact_capture.CHUNK, self.channel, 2, self.wire)
        self.compact(tail=entry[:-2])
        code, report = self.run_census(0, 1)
        self.assertEqual(code, 2)
        coverage = report["capture_coverage"]
        self.assertEqual(coverage["inventory_status"], "matched")
        self.assertEqual(coverage["selected_file_status"], "partial")
        self.assertEqual(len(coverage["compact_integrity_failures"]), 1)
        self.assertEqual(coverage["compact_integrity_checked"], 0)
        self.assertEqual(report["wire_accounting"]["packet_types"]["0x2F"]["wire_crc_verified"], 1)

    def test_invalid_container_header_is_a_file_failure_not_a_crash(self):
        (self.root / "bad.strapcap").write_bytes(b"STRAPC02")
        code, report = self.run_census(0, 1)
        self.assertEqual(code, 2)
        coverage = report["capture_coverage"]
        self.assertEqual(coverage["selected_file_status"], "partial")
        self.assertEqual(coverage["replayed_by_format"], {})
        self.assertEqual(len(coverage["compact_integrity_failures"]), 1)
        self.assertEqual(len(report["errors"]), 1)
