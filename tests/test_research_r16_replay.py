"""Synthetic replay fixtures; not hardware or clinical validation."""
import unittest

from whoop.crc import crc16_modbus
from whoop.framing import build_frame, INBOUND_MARKER
from whoop.research_r16_replay import compare_r16_replay


def frame(kind, index=1, sample=1):
    inner = bytearray(1572)
    inner[0:2] = bytes((kind, 16))
    inner[3:7] = index.to_bytes(4, "little")
    inner[7:11] = (1800000000 + index).to_bytes(4, "little")
    inner[24:26] = (500).to_bytes(2, "little")
    inner[28] = sample
    raw = bytearray(build_frame(bytes(inner)))
    raw[4:6] = INBOUND_MARKER
    raw[6:8] = crc16_modbus(bytes(raw[:6])).to_bytes(2, "little")
    return bytes(raw)


class R16ReplayTests(unittest.TestCase):
    def test_match_and_duplicate(self):
        live = frame(0x2B)
        r = compare_r16_replay([live, live, frame(0x2F)])
        self.assertEqual((r.matched, r.duplicates, r.live_samples, r.stored_samples),
                         (1, 1, 500, 500))

    def test_payload_difference_and_unpaired(self):
        r = compare_r16_replay([frame(0x2B), frame(0x2F, sample=2),
                                frame(0x2B, index=2)])
        self.assertEqual((r.mismatched, r.live_only), (1, 1))

    def test_conflicting_duplicate_excluded(self):
        r = compare_r16_replay([frame(0x2B), frame(0x2B, sample=2), frame(0x2F)])
        self.assertEqual((r.conflicts, r.matched, r.stored_only), (1, 0, 0))

    def test_crc_failure(self):
        damaged = bytearray(frame(0x2B))
        damaged[40] ^= 1
        r = compare_r16_replay([bytes(damaged), frame(0x2F)])
        self.assertEqual((r.rejected, r.stored_only), (1, 1))
