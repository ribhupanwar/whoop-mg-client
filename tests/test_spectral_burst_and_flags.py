import json
import unittest
from pathlib import Path

from whoop.accuracy.spectral_burst import (
    MAX_SPECTRAL_BURST_SECONDS,
    decode_cardiac_flag_diagnostics,
    parse_spectral_bursts,
)


class SpectralBurstAndCardiacFlagTests(unittest.TestCase):
    def test_decode_cardiac_flag_diagnostics_none_and_bits(self):
        none_res = decode_cardiac_flag_diagnostics(None)
        self.assertTrue(all(v is None for v in none_res.values()))

        res = decode_cardiac_flag_diagnostics(0xD1)  # bits 0, 4, 6, 7
        self.assertEqual(res["ppg_gate_bit0"], True)
        self.assertEqual(res["strap_fit_state2_bit3"], False)
        self.assertEqual(res["ch1_spectral_ratio_low_bit4"], True)
        self.assertEqual(res["ch2_spectral_ratio_low_bit5"], False)
        self.assertEqual(res["multimodal_gt5_peaks_bit6"], True)
        self.assertEqual(res["fft_hr_disagreement_gt10bpm_bit7"], True)

    def test_parse_spectral_bursts_frames_and_gap_handling(self):
        samples = [
            (100, 140, 0x80),
            (101, 210, 0x00),
            (102, 70, 0x00),
            (103, 186, 0x00),
            (104, 185, 0x00),
            (105, 141, 0x00),
            (106, 211, 0x00),
            (107, 70, 0x00),
            (108, 187, 0x00),
            (109, 184, 0x00),
            (110, 99, 0x00),  # incomplete tail frame dropped
            (115, 120, 0x80), # gap starts second burst
            (116, 180, 0x00),
        ]
        bursts = parse_spectral_bursts(samples)
        self.assertEqual(len(bursts), 2)
        self.assertEqual(bursts[0].start_unix, 100)
        self.assertEqual(bursts[0].length_s, 11)
        self.assertEqual(len(bursts[0].frames), 2)
        self.assertEqual(
            (bursts[0].frames[0].peak1_bpm, bursts[0].frames[0].peak2_bpm, bursts[0].frames[0].peak3_bpm),
            (140, 210, 70),
        )
        self.assertEqual(bursts[0].frames[1].db1_raw, 187)
        self.assertEqual(bursts[1].length_s, 2)
        self.assertEqual(bursts[1].frames, ())

    def test_parse_spectral_bursts_caps_at_460_seconds(self):
        samples = [(i, i % 250, 0x80 if i == 0 else 0x00) for i in range(500)]
        bursts = parse_spectral_bursts(samples)
        self.assertEqual(len(bursts), 1)
        self.assertEqual(bursts[0].length_s, MAX_SPECTRAL_BURST_SECONDS)
        self.assertEqual(len(bursts[0].frames), MAX_SPECTRAL_BURST_SECONDS // 5)

    def test_v10_type40_cross_stream_fixture_invariants(self):
        path = Path(__file__).resolve().parents[1] / "tools" / "research" / "v10_type40_cross_stream_fixtures.json"
        data = json.loads(path.read_text(encoding="utf-8"))
        self.assertFalse(data["binary_equivalence_assumed"])
        self.assertEqual(data["burst_cap_and_peak_count_specs"]["burst_index_cap_s"], MAX_SPECTRAL_BURST_SECONDS)
        bits = data["cross_stream_type40_by_inner25_bit"]
        total = data["type40_live_rr_total_matched_s"]
        for k in ("0", "3", "4", "5", "6", "7"):
            self.assertEqual(bits[k]["n_on"] + bits[k]["n_off"], total)
        # Bit 5 OFF achieves <3.5% >=10 bpm error; Bit 5 ON jumps >9x.
        self.assertLess(bits["5"]["ge10_off_pct"], 3.5)
        self.assertGreater(bits["5"]["ge10_on_pct"], bits["5"]["ge10_off_pct"] * 9.0)
        self.assertGreater(bits["6"]["ge10_on_pct"], bits["6"]["ge10_off_pct"] * 6.0)
        self.assertGreater(bits["4"]["ge10_on_pct"], bits["4"]["ge10_off_pct"] * 5.0)


if __name__ == "__main__":
    unittest.main()
