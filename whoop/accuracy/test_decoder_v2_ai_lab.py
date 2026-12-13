import unittest
from unittest.mock import patch

from whoop.accuracy.decoder_v2_ai_lab import analyze_batch, ask_local_ollama
from whoop.accuracy.gen5_frame_validation import Frame, encode_frame


def wire(rev=51, marker=0):
    b = bytearray(76)
    b[0], b[1], b[30] = 0x2F, rev, marker
    return encode_frame(Frame(field=0, inner=bytes(b)))


class DecoderV2AILabTests(unittest.TestCase):
    def test_unknown_variability_and_counts(self):
        report = analyze_batch([wire(marker=1), wire(marker=2), b"broken"])
        self.assertEqual(report.total, 3)
        self.assertEqual(report.invalid, 1)
        self.assertEqual(report.revisions["51"], 2)
        self.assertEqual(report.unknown_offset_variability["76:30"], 2)

    def test_batch_limit(self):
        with self.assertRaises(ValueError):
            analyze_batch([wire(), wire()], max_frames=1)

    def test_no_remote_ai_endpoints(self):
        report = analyze_batch([wire()])
        for url in ("https://example.com", "http://192.168.1.4:11434",
                    "http://user:pw@localhost:11434", "http://localhost:11434/path"):
            with self.subTest(url=url), self.assertRaises(ValueError):
                ask_local_ollama(report, model="qwen", endpoint=url)

    def test_local_ai_is_opt_in_only(self):
        with patch("urllib.request.urlopen") as request:
            analyze_batch([wire()])
            request.assert_not_called()


if __name__ == "__main__":
    unittest.main()
