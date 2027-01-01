import json
from pathlib import Path
import tempfile
import unittest
import zipfile

from tools.v18_relationship_audit import audit_archive, decode_history_start_wire
from whoop import compact_capture
from whoop.framing import build_frame, INBOUND_MARKER
from whoop.crc import crc16_modbus

CHANNEL = "fd4b0005-cce1-4033-93ce-002d5875f58a"


def inbound_frame(inner):
    frame = bytearray(build_frame(inner))
    frame[4:6] = INBOUND_MARKER
    frame[6:8] = crc16_modbus(frame[:6]).to_bytes(2, "little")
    return bytes(frame)


def v18(active=False, mismatch=False):
    inner = bytearray(112)
    inner[:2] = b"\x2f\x12"
    inner[15:18] = b"\x01\x00\x04"
    inner[32] = 255
    if active:
        inner[24] = 64
        inner[28] = 0 if mismatch else 64
        inner[27] = 64
        inner[73] = 0 if mismatch else 32
        inner[97] = 5
        inner[100:102] = b"\x80\x80"
    return bytes(inner)


def raw(payload):
    return {"uuid": CHANNEL, "chunk": payload.hex()}


def jsonl(*rows):
    return "\n".join(json.dumps(row) for row in rows) + "\n"


class V18DirectZipTests(unittest.TestCase):
    def test_fragmentation_mirror_and_assertion_only_are_separate(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "diag.zip"
            a, b = v18(True), v18(True, True)
            wire = build_frame(a)
            with zipfile.ZipFile(path, "w") as z:
                z.writestr("captures/a.jsonl", jsonl(
                    {"marker": "start", "firmware": "50.43.1.0"},
                    raw(wire[:37]), raw(wire[37:]),
                    {"frame": {"uuid": CHANNEL, "inner": a.hex()}},
                    {"event": "frame", "uuid": CHANNEL, "crc_ok": True,
                     "inner_hex": b.hex()},
                    raw(build_frame(b)),
                ))
                z.writestr("captures/empty.jsonl", "")
                z.writestr("history.sqlite", b"not a capture")
            result = audit_archive(path)
            c = result["totals"]
            self.assertTrue(result["complete"])
            self.assertEqual(c["capture_members"], 2)
            self.assertEqual(c["members_read"], 1)
            self.assertEqual(c["wire_crc_verified"], 2)
            self.assertEqual(c["explicit_frame_rows_ignored"], 2)
            self.assertEqual(c["v18_occurrences"], 2)
            self.assertEqual(c["b24_b28_bit6_active_trials"], 2)
            self.assertEqual(c["b24_b28_bit6_active_matches"], 1)
            self.assertEqual(c["b27_b73_state_active_matches"], 1)
            self.assertEqual(c["b97_nonzero_both_psnr_80"], 2)
            self.assertEqual(result["target_byte_histograms"]["97"], {5: 2})
            self.assertEqual(result["firmware_marker_cohorts"]["marker:50.43.1.0"]["v18_occurrences"], 2)
            self.assertEqual(list(Path(tmp).iterdir()), [path])

    def test_compact_member_and_mixed_firmware_are_not_extracted(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "diag.zip"
            inner = v18()
            wire = build_frame(inner)
            blob = compact_capture.MAGIC
            blob += compact_capture.encode_record(compact_capture.MARKER, "", 0,
                b'{"firmware":"50.43.1.0"}')
            blob += compact_capture.encode_record(compact_capture.MARKER, "", 1,
                b'{"firmware":"50.44.1.0"}')
            blob += compact_capture.encode_record(compact_capture.CHUNK, CHANNEL, 2, wire[:31])
            blob += compact_capture.encode_record(compact_capture.CHUNK, CHANNEL, 3, wire[31:])
            blob += compact_capture.encode_record(compact_capture.FRAME, CHANNEL, 4, inner)
            with zipfile.ZipFile(path, "w") as z:
                z.writestr("captures/passive.strapcap", blob)
            result = audit_archive(path)
            self.assertTrue(result["complete"])
            self.assertEqual(result["totals"]["v18_occurrences"], 1)
            self.assertEqual(result["totals"]["explicit_frame_rows_ignored"], 1)
            self.assertEqual(result["firmware_marker_cohorts"]["mixed_markers"]["v18_occurrences"], 1)
            self.assertEqual(list(Path(tmp).iterdir()), [path])

    def test_bad_crc_and_torn_compact_member_fail_closed(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "diag.zip"
            inner = v18()
            wire = build_frame(inner)
            broken = wire[:-1] + bytes([wire[-1] ^ 1])
            blob = compact_capture.MAGIC + compact_capture.encode_record(
                compact_capture.CHUNK, CHANNEL, 0, wire)
            with zipfile.ZipFile(path, "w") as z:
                z.writestr("captures/bad.jsonl", jsonl(raw(broken)))
                z.writestr("captures/torn.strapcap", blob + b"SC")
                z.writestr("captures/clean.jsonl", jsonl(raw(wire)))
            result = audit_archive(path)
            self.assertFalse(result["complete"])
            self.assertEqual(result["totals"]["read_errors"], 1)
            self.assertEqual(result["totals"]["v18_occurrences"], 1)
            self.assertGreater(result["totals"]["bad_wire_frames"], 0)

    def test_status_words_and_byte97_counterexamples_are_not_collapsed(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "diag.zip"
            a = bytearray(v18())
            a[67:73] = bytes.fromhex("400b010c060c")
            a[97] = 5
            a[100:102] = b"\x01\x02"
            b = bytearray(a)
            b[68] |= 0x20
            b[100:102] = b"\x80\x80"
            with zipfile.ZipFile(path, "w") as z:
                z.writestr("captures/a.jsonl", jsonl(raw(build_frame(a)), raw(build_frame(b))))
            result = audit_archive(path)
            self.assertTrue(result["complete"])
            c = result["totals"]
            self.assertEqual(c["status_word_channel_012_matches"], 2)
            self.assertEqual(c["status2_bits2_3_nonzero"], 2)
            self.assertEqual(c["status_first_two_only_upper_nibble_nonzero"], 1)
            self.assertEqual(c["status_upper_pattern_000"], 1)
            self.assertEqual(c["status_upper_pattern_100"], 1)
            self.assertEqual(c["b97_nonzero_neither_psnr_80"], 1)
            self.assertEqual(c["b97_nonzero_both_psnr_80"], 1)
            self.assertEqual(result["target_byte_histograms"]["71"], {6: 2})

    def test_reference_spectral_code_counts_use_only_crc_verified_wire(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "diag.zip"
            rows = []
            for code in (0, 33, 33, 255):
                payload = bytearray(v18())
                payload[97] = code
                payload[100:102] = b"\x80\x80" if code == 33 else b"\x01\x02"
                rows.append(raw(build_frame(payload)))
            # An explicit decoded-frame mirror cannot count as raw proof.
            rows.append({"event": "frame", "uuid": CHANNEL, "inner_hex": bytes(payload).hex()})
            with zipfile.ZipFile(path, "w") as z:
                z.writestr("captures/spectrum.jsonl", jsonl(*rows))
            result = audit_archive(path)
            self.assertTrue(result["complete"])
            c = result["totals"]
            self.assertEqual(c["b97_reference_occurrences"], 4)
            self.assertEqual(c["b97_reference_zero_trials"], 1)
            self.assertEqual(c["b97_reference_interior_trials"], 2)
            self.assertEqual(c["b97_reference_ceiling_trials"], 1)
            self.assertEqual(c["b97_code_33_trials"], 2)
            self.assertEqual(c["b97_code_33_both_psnr_80"], 2)
            self.assertEqual(c["b97_reference_ceiling_neither_psnr_80"], 1)
            self.assertEqual(c["explicit_frame_rows_ignored"], 1)
            self.assertEqual(c["b97_nonzero_trials"], 3)

    def test_reference_spectral_grid_and_gait_wire_integration(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "diag.zip"
            a = bytearray(v18())
            a[97], a[55] = 0, 2
            a[51:53] = (255).to_bytes(2, "little")
            b = bytearray(a)
            b[97], b[55] = 144, 1
            b[51:53] = (256).to_bytes(2, "little")
            bad = build_frame(a)
            bad = bad[:-1] + bytes([bad[-1] ^ 1])
            with zipfile.ZipFile(path, "w") as z:
                z.writestr("captures/a.jsonl", jsonl(
                    raw(build_frame(a)), raw(build_frame(b)),
                    {"event": "frame", "uuid": CHANNEL, "inner_hex": a.hex()},
                ))
                z.writestr("captures/bad.jsonl", jsonl(raw(bad)))
            result = audit_archive(path)
            self.assertFalse(result["complete"])
            c = result["totals"]
            self.assertEqual(c["reference_spectral_gait_occurrences"], 2)
            self.assertEqual(c["reference_spectral_zero_gait_2_cadence_ff"], 1)
            self.assertEqual(c["reference_spectral_interior_gait_1_cadence_wide"], 1)
            self.assertEqual(c["explicit_frame_rows_ignored"], 1)
            self.assertGreater(c["bad_wire_frames"], 0)
            grid = result["reference_spectral_grid"]
            self.assertEqual(grid["reference_real_fft_points"], 2048)
            self.assertEqual(grid["reference_bin_cycles_per_minute"], 0.732421875)
            self.assertFalse(grid["physical_frequency_verified"])

    def test_spectral_fit_and_r28_candidates_require_crc_verified_wire(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "diag.zip"
            payload = bytearray(v18())
            payload[73] = 8
            payload[25] = 8
            payload[97] = 33
            r28 = b"\x2f\x1c" + bytes(14)
            live = b"\x2b\x1c" + bytes(18)
            event = b"\x31\x1c" + bytes(14)
            broken = build_frame(r28)
            broken = broken[:-1] + bytes([broken[-1] ^ 1])
            with zipfile.ZipFile(path, "w") as z:
                z.writestr("captures/a.jsonl", jsonl(
                    raw(build_frame(payload)), raw(build_frame(r28)),
                    raw(build_frame(live)), raw(build_frame(event)),
                    {"event": "frame", "uuid": CHANNEL, "inner_hex": r28.hex()},
                ))
                z.writestr("captures/bad.jsonl", jsonl(raw(broken)))
            report = audit_archive(path)
            self.assertFalse(report["complete"])
            c = report["totals"]
            self.assertEqual(c["spectral_fit_occurrences"], 1)
            self.assertEqual(c["spectral_fit_state_2_b25_bit3_1"], 1)
            self.assertEqual(c["spectral_fit_state_2_b97_code_33"], 1)
            self.assertEqual(c["r28_history_candidate_occurrences"], 1)
            self.assertEqual(c["r28_history_candidate_inner_len_16"], 1)
            self.assertEqual(c["r28_live_candidate_occurrences"], 1)
            self.assertEqual(c["r28_live_candidate_inner_len_20"], 1)
            self.assertEqual(c["explicit_frame_rows_ignored"], 1)
            self.assertGreater(c["bad_wire_frames"], 0)

    def test_reference_motion_census_uses_wire_only_and_separates_routes(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "diag.zip"
            history = bytearray(1232)
            history[:2] = b"\x2f\x15"
            history[16:18] = (99).to_bytes(2, "little")
            history[622:624] = (99).to_bytes(2, "little")
            live = bytearray(history)
            live[0] = 0x2B
            live[16:18] = (100).to_bytes(2, "little")
            broken = build_frame(history)
            broken = broken[:-1] + bytes([broken[-1] ^ 1])
            with zipfile.ZipFile(path, "w") as z:
                z.writestr("captures/motion.jsonl", jsonl(
                    raw(build_frame(history)), raw(build_frame(live)),
                    {"event": "frame", "uuid": CHANNEL, "inner_hex": history.hex()},
                ))
                z.writestr("captures/bad.jsonl", jsonl(raw(broken)))
            result = audit_archive(path)
            self.assertFalse(result["complete"])
            c = result["totals"]
            self.assertEqual(c["r21_reference_motion_history_occurrences"], 1)
            self.assertEqual(c["r21_reference_motion_history_short_accel"], 1)
            self.assertEqual(c["r21_reference_motion_history_declared_positions"], 99)
            self.assertEqual(c["r21_reference_motion_history_reference_hold_positions"], 1)
            self.assertEqual(c["r21_reference_motion_live_occurrences"], 1)
            self.assertEqual(c["r21_reference_motion_live_full_accel"], 1)
            self.assertEqual(c["r21_reference_motion_live_declared_positions"], 100)
            self.assertEqual(c["r21_reference_motion_live_reference_hold_positions"], 0)
            self.assertEqual(c["explicit_frame_rows_ignored"], 1)
            self.assertGreater(c["bad_wire_frames"], 0)

    def test_route_reset_preserves_prior_wire_errors_and_partial_bytes(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "diag.zip"
            wire = build_frame(v18())
            broken = wire[:-1] + bytes([wire[-1] ^ 1])
            with zipfile.ZipFile(path, "w") as z:
                z.writestr("captures/a.jsonl", jsonl(
                    raw(broken), raw(wire[:37]),
                    {"uuid": CHANNEL, "chunk": "invalid"},
                    raw(wire),
                ))
            result = audit_archive(path)
            c = result["totals"]
            self.assertFalse(result["complete"])
            self.assertEqual(c["bad_chunk"], 1)
            self.assertGreater(c["bad_wire_frames"], 0)
            self.assertEqual(c["partial_wire_bytes"], 37)
            self.assertEqual(c["v18_occurrences"], 1)

    def test_every_inner_offset_is_counted_without_assigning_semantics(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "diag.zip"
            inner = bytearray(v18())
            for offset in (13, 52, 57, 75, 96, 102, 109, 111):
                inner[offset] = offset
            with zipfile.ZipFile(path, "w") as z:
                z.writestr("captures/a.jsonl", jsonl(raw(build_frame(inner))))
            report = audit_archive(path)
            self.assertTrue(report["complete"])
            hist = report["target_byte_histograms"]
            self.assertEqual(set(hist), {str(i) for i in range(112)})
            for i, value in enumerate(inner):
                self.assertEqual(hist[str(i)], {value: 1})

    def test_static_writer_comparison_is_counted_by_cohort_without_rejecting_mismatch(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "diag.zip"
            a = bytearray(v18())
            a[96:102] = bytes.fromhex("01fffeff8080")
            b = bytearray(v18())
            b[75] = 1
            b[100] = 128
            with zipfile.ZipFile(path, "w") as z:
                z.writestr("captures/a.jsonl", jsonl(
                    {"marker": "start", "firmware": "50.44.1.0"},
                    raw(build_frame(a)), raw(build_frame(b)),
                    {"frame": {"uuid": CHANNEL, "inner": a.hex()}},
                ))
            result = audit_archive(path)
            c = result["totals"]
            self.assertTrue(result["complete"])
            self.assertEqual(c["v18_occurrences"], 2)
            self.assertEqual(c["fw5041_r18_trials"], 2)
            self.assertEqual(c["fw5041_r18_zero_shape_match"], 1)
            self.assertEqual(c["fw5041_r18_zero_shape_mismatch"], 1)
            self.assertEqual(c["fw5041_r18_nonzero_region_75_95"], 1)
            self.assertEqual(c["fw5041_r18_byte97_ceiling"], 1)
            self.assertEqual(c["fw5041_r18_signed_pair_80_both"], 1)
            self.assertEqual(c["fw5041_r18_signed_pair_80_one"], 1)
            cohort = result["firmware_marker_cohorts"]["marker:50.44.1.0"]
            self.assertEqual(cohort["fw5041_r18_trials"], 2)
            self.assertTrue(result["static_writer_reference"]["comparison_only"])
            self.assertFalse(result["static_writer_reference"]["record_provenance_verified"])

    def test_zero_only_agreement_is_not_active_evidence(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "diag.zip"
            with zipfile.ZipFile(path, "w") as z:
                z.writestr("captures/a.jsonl", jsonl(raw(build_frame(v18()))))
            result = audit_archive(path)
            self.assertTrue(result["complete"])
            c = result["totals"]
            self.assertEqual(c["b24_b28_bit6_matches"], 1)
            self.assertEqual(c["b24_b28_bit6_active_trials"], 0)
            self.assertEqual(c["b27_b73_state_active_trials"], 0)

    def test_offset_bit_summaries_and_extended_cardiac_counters(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "diag.zip"
            a = bytearray(v18())
            a[96] = 0x01
            a[25] = 0x01
            a[73] = 0x01
            a[27] = 0x10  # word bit 12 set
            b = bytearray(v18())
            b[96] = 0x01
            b[25] = 0x00
            b[73] = 0x01  # deliberate mismatch on b25_b73_bit0
            b[27] = 0x80  # word bit 15 set
            with zipfile.ZipFile(path, "w") as z:
                z.writestr(
                    "captures/a.jsonl",
                    jsonl(raw(build_frame(a)), raw(build_frame(b))),
                )
            result = audit_archive(path)
            self.assertTrue(result["complete"])
            c = result["totals"]
            self.assertEqual(c["b25_b73_bit0_active_trials"], 2)
            self.assertEqual(c["b25_b73_bit0_active_matches"], 1)
            self.assertEqual(c["b27_bit4_set"], 1)
            self.assertEqual(c["b27_bit7_set"], 1)

            s = result["offset_bit_summaries"]
            self.assertEqual(s["13"]["classification"], "constant_zero")
            self.assertEqual(s["13"]["varying_bits"], 0)
            self.assertEqual(s["96"]["classification"], "constant_nonzero")
            self.assertEqual(s["96"]["or_mask"], 0x01)
            self.assertEqual(s["96"]["and_mask"], 0x01)
            self.assertEqual(s["96"]["bit_counts"][0], 2)
            self.assertEqual(s["27"]["classification"], "variable")
            self.assertEqual(s["27"]["or_mask"], 0x90)
            self.assertEqual(s["27"]["and_mask"], 0x00)
            self.assertEqual(s["27"]["varying_bits"], 0x90)
            self.assertEqual(s["27"]["bit_counts"][4], 1)
            self.assertEqual(s["27"]["bit_counts"][7], 1)

    def test_history_start_wire_frame_attributes_cohort_without_marker(self):
        # Exact 40-byte HISTORY_START (0x31/0x01) layout: 50.44.1.0, sigproc 12.0.6, hw13/pcba69/opt0.
        hs_inner = bytes.fromhex(
            "313d01e82d1c6bc2150d0000004500000000000000320000002c00000001000000000000000c0006"
        )
        decoded = decode_history_start_wire(hs_inner)
        self.assertEqual(decoded, {
            "hardware_family": 13,
            "pcba_revision": 69,
            "optical_revision": 0,
            "firmware": "50.44.1.0",
            "sigproc": "12.0.6",
        })
        self.assertIsNone(decode_history_start_wire(hs_inner[:-1]))

        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "diag.zip"
            with zipfile.ZipFile(path, "w") as z:
                z.writestr(
                    "captures/wire_only.jsonl",
                    jsonl(raw(inbound_frame(hs_inner)), raw(inbound_frame(v18()))),
                )
            report = audit_archive(path)
            self.assertTrue(report["complete"])
            self.assertEqual(report["totals"]["history_start_wire_frames"], 1)
            expected_cohort = "wire_history_start:50.44.1.0/sp12.0.6/hw13-pcba69-opt0"
            self.assertIn(expected_cohort, report["firmware_marker_cohorts"])
            self.assertEqual(report["firmware_marker_cohorts"][expected_cohort]["v18_occurrences"], 1)

    def test_reference_config_summary_requires_verified_raw_wire(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "diag.zip"
            inner = bytearray(52)
            inner[:4] = bytes([0x30, 0, 0x3D, 0])
            inner[10:13] = bytes([40, 0, 2])
            inner[45:48] = bytes([11, 1, 0x81])
            wire = build_frame(inner)
            bad = wire[:-1] + bytes([wire[-1] ^ 1])
            different = bytearray(inner)
            different[12] = 3
            mismatch = bytearray(inner)
            mismatch[47] = 0x10
            with zipfile.ZipFile(path, "w") as z:
                z.writestr("captures/config.jsonl", jsonl(
                    raw(wire[:23]), raw(wire[23:]),
                    raw(build_frame(different)),
                    raw(build_frame(mismatch)),
                    {"event": "frame", "uuid": CHANNEL, "inner_hex": inner.hex()},
                ))
                z.writestr("captures/bad.jsonl", jsonl(raw(bad)))
            report = audit_archive(path)
            c = report["totals"]
            self.assertFalse(report["complete"])
            self.assertEqual(c["wire_crc_verified"], 3)
            self.assertGreater(c["bad_wire_frames"], 0)
            self.assertEqual(c["explicit_frame_rows_ignored"], 1)
            self.assertEqual(c["reference_config_summary_event_occurrences"], 3)
            self.assertEqual(c["reference_config_summary_matching_shape"], 2)
            self.assertEqual(c["reference_config_summary_different_shape"], 1)
            self.assertEqual(c["reference_config_summary_matching_triplet"], 1)
            self.assertEqual(c["reference_config_summary_different_triplet"], 1)
            self.assertFalse(report["reference_config_summary"]["physical_summary_verified"])

    def test_reference_record_layout_audit_does_not_reject_size_differences(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "diag.zip"
            exact = bytes([0x2B, 16]) + bytes(1570)
            different = bytes([0x2B, 16]) + bytes(1574)
            r28 = bytes([0x2F, 28]) + bytes(14)
            event = bytes([0x31, 16]) + bytes(14)
            with zipfile.ZipFile(path, "w") as z:
                z.writestr("captures/layout.jsonl", jsonl(
                    raw(build_frame(exact)), raw(build_frame(different)),
                    raw(build_frame(r28)), raw(build_frame(event)),
                    {"event": "frame", "uuid": CHANNEL, "inner_hex": exact.hex()},
                ))
            result = audit_archive(path)
            self.assertTrue(result["complete"])
            c = result["totals"]
            self.assertEqual(c["wire_crc_verified"], 4)
            self.assertEqual(c["reference_record_layout_occurrences"], 2)
            self.assertEqual(c["reference_r16_live_matching_size"], 1)
            self.assertEqual(c["reference_r16_live_different_size"], 1)
            self.assertEqual(c["r28_history_candidate_occurrences"], 1)
            self.assertEqual(c["explicit_frame_rows_ignored"], 1)
            self.assertFalse(result["reference_record_layout"]["complete_writer_inventory"])

    def test_spo2_classification_and_multirevision_wire_counters(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "diag.zip"
            a = bytearray(v18())
            a[74] = 95  # pct
            b = bytearray(v18())
            b[74] = 0x80  # saturated
            c_rec = bytearray(v18())
            c_rec[74] = 0x20  # diagnostic
            v26 = bytearray(76)
            v26[0], v26[1] = 0x2F, 26
            v20 = bytearray(2128)
            v20[0], v20[1] = 0x2B, 20
            with zipfile.ZipFile(path, "w") as z:
                z.writestr(
                    "captures/multi.jsonl",
                    jsonl(
                        raw(build_frame(a)),
                        raw(build_frame(b)),
                        raw(build_frame(c_rec)),
                        raw(build_frame(v26)),
                        raw(build_frame(v20)),
                    ),
                )
            report = audit_archive(path)
            self.assertTrue(report["complete"])
            t = report["totals"]
            self.assertEqual(t["spo2_b74_pct"], 1)
            self.assertEqual(t["spo2_b74_saturated"], 1)
            self.assertEqual(t["spo2_b74_diagnostic"], 1)
            self.assertEqual(t["v26_occurrences"], 1)
            self.assertEqual(t["v20_occurrences"], 1)


if __name__ == "__main__":
    unittest.main()
