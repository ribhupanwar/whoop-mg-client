import tempfile
import unittest
from pathlib import Path

from tools.capture_reader import iter_inner_frames
from whoop import compact_capture as capture
from whoop.framing import build_frame
from whoop.revision_verification import CaptureReplay


class CompactCaptureTests(unittest.TestCase):
    def test_fragments_frame_only_rows_and_retransmissions(self):
        channel = "fd4b0005-cce1-4033-93ce-002d5875f58a"
        raw = bytes((0x2f, 18, 0, 0)) + bytes(range(108))
        wire = build_frame(raw)
        explicit = bytes((0x2f, 26, 0, 0)) + bytes(range(72))
        entries = [
            capture.encode_record(capture.CHUNK, channel, 1, wire[:11]),
            capture.encode_record(capture.CHUNK, channel, 3, wire[11:]),
            capture.encode_record(capture.FRAME, channel, 3, raw),
            capture.encode_record(capture.CHUNK, channel, 7, wire),
            capture.encode_record(capture.FRAME, channel, 8, explicit),
        ]
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "sample.strapcap"
            path.write_bytes(capture.MAGIC + b"".join(entries))
            self.assertEqual(list(iter_inner_frames(path)), [raw, raw, explicit])
            self.assertEqual(len(list(capture.records(path, strict=True))), 5)
            replay = CaptureReplay()
            replay.ingest_file(path)
            self.assertEqual([item.inner for item in replay.frames], [raw, raw, explicit])

    def test_resynchronizes_after_bad_crc_and_keeps_prefix_before_torn_tail(self):
        good = capture.encode_record(capture.FRAME, "history", 1, b"a")
        bad = capture.encode_record(capture.FRAME, "history", 2, b"b")
        last = capture.encode_record(capture.FRAME, "history", 3, b"c")
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "sample.strapcap"
            path.write_bytes(capture.MAGIC + good + bad[:-1] + bytes([bad[-1] ^ 3]) + last + good[:-2])
            self.assertEqual(list(iter_inner_frames(path)), [b"a", b"c"])
            with self.assertRaisesRegex(ValueError, "checksum"):
                list(capture.records(path, strict=True))

    def test_disallows_unknown_headers_and_unbounded_record_sizes(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "sample.strapcap"
            path.write_bytes(b"STRAPC02")
            with self.assertRaisesRegex(ValueError, "unrecognized"):
                list(capture.records(path))
        with self.assertRaises(ValueError):
            capture.encode_record(capture.CHUNK, "a" * 65, 1, b"data")
