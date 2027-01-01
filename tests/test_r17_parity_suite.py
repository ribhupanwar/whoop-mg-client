"""Comprehensive R17 ECG parity, malformed-packet, firmware-variation, and
variability-field investigation tests.

All wire fixtures are synthetic, built from the NOOP v12+ (``0bec5566``,
``825db22b``, ``2a1de760``) and OpenStrap (``cebbc689``, ``dc699ce4``) verified
R17 layout. No real WHOOP MG R17 capture exists in the workspace or upstream
reference repositories.
"""

from __future__ import annotations

import unittest

from whoop.framing import parse_frame as whoop_py_parse_frame
from whoop.research_r17_ecg import parse_r17 as strap_py_parse_r17
from whoop.research_r17_parity import (
    GEN5_DIR_INBOUND,
    GEN5_DIR_OUTBOUND,
    IndependentGen5Reassembler,
    R17_PACKET_TYPE_STORED,
    build_gen5_frame,
    build_r17_inner_bytes,
    decode_r17_frame,
    decode_r17_inner,
    decode_strap_gen5_frame,
    decode_strap_mg_ecg_frame,
    decode_strap_mg_ecg_inner,
    main as parity_cli_main,
    rr_rmssd_ms,
    strap_variability_candidate,
    swift_round_half_away_from_zero,
    synthesize_ecg_from_rr,
    verify_all_discrepancies,
    verify_gen5_frame,
    waveform_rms_successive_diff,
)


class DifferentialParityTests(unittest.TestCase):
    """Compare independent decoder, STRAP Swift mirror, and STRAP research Python."""

    def test_standard_240b_frames_match_across_all_three_decoders(self):
        cases = [
            [],
            [0, -1, 0x1234],
            [-32768, -5396, -1, 0, 1, 3377, 32767],
            [i - 20 for i in range(49)],
            [(-1) ** i * (i * 17) for i in range(100)],
        ]
        for idx, samples in enumerate(cases):
            inner = build_r17_inner_bytes(
                samples=samples,
                sequence=23940969 + idx,
                strap_seconds=1787823784 + idx,
                subseconds=16384,
                quality=3 if idx % 2 else 1,
                flags=0x0C if idx == 4 else 0x0A,
                result=1 if idx == 4 else 0,
                s2_state=2 if idx == 4 else 1,
                progress=100 if idx == 4 else (3 + idx * 10),
                unreadable=0x05 if idx == 1 else 0,
                average_hr=77,
                live_hr=78,
                variability=0xFFFF if idx % 2 == 0 else (29 + idx),
            )
            frame = build_gen5_frame(inner, direction=GEN5_DIR_INBOUND)
            self.assertEqual(len(frame), 240)

            ind = decode_r17_frame(frame)
            strap_sw = decode_strap_mg_ecg_frame(frame)
            strap_py = strap_py_parse_r17(whoop_py_parse_frame(frame))

            self.assertIsNotNone(ind)
            self.assertIsNotNone(strap_sw)
            self.assertIsNotNone(strap_py)

            self.assertEqual(ind.samples, strap_sw.samples)
            self.assertEqual(ind.samples, strap_py.samples)
            self.assertEqual(ind.status.quality_raw, strap_sw.status.quality_code)
            self.assertEqual(ind.status.flags_raw, strap_sw.status.state_bits)
            self.assertEqual(ind.status.presence, strap_sw.status.presence)
            self.assertEqual(ind.status.result_raw, strap_sw.status.classifier_code)
            self.assertEqual(ind.status.s2_state_raw, strap_sw.status.classifier_state)
            self.assertEqual(ind.status.progress_raw, strap_sw.status.progress_raw)
            self.assertEqual(ind.status.is_terminal, strap_sw.status.is_terminal)
            self.assertEqual(ind.status.is_invalid, strap_sw.status.is_invalid)
            self.assertEqual(ind.status.unreadable_raw, strap_sw.status.flags_raw)
            self.assertEqual(ind.status.unreadable_reasons, strap_sw.status.unreadable_reasons)
            self.assertEqual(ind.status.average_hr, strap_sw.status.hr_related_raw)
            self.assertEqual(ind.status.live_hr, strap_sw.status.additional_hr_raw)
            self.assertEqual(ind.status.variability_raw, strap_sw.status.variability_raw)
            self.assertEqual(ind.status.variability_raw, strap_py.status.variability_raw)

    def test_fragmented_ble_reassembly_with_embedded_0xaa_matches(self):
        # Embed 0xAA bytes inside sample values and split BLE chunks directly on them.
        samples = [-21846, 0x2AAA, -1, 0x1234]  # -21846 == 0xAAAA as signed i16 LE
        inner = build_r17_inner_bytes(samples=samples, sequence=99, variability=0)
        self.assertIn(0xAA, inner[26:34])
        frame = build_gen5_frame(inner, direction=GEN5_DIR_INBOUND)

        # Prefix with noise and cut right across the embedded 0xAA inside the payload.
        stream = b"\x00\x55\xAA\x01\x05\x00" + frame + b"\x99"
        aa_idx = stream.index(0xAA, 15)
        reassembler = IndependentGen5Reassembler()
        out = []
        for chunk in (stream[:aa_idx], stream[aa_idx : aa_idx + 17], stream[aa_idx + 17 :]):
            out.extend(reassembler.feed(chunk))

        self.assertEqual(len(out), 1)
        ind = decode_r17_frame(out[0])
        strap_sw = decode_strap_mg_ecg_frame(out[0])
        self.assertIsNotNone(ind)
        self.assertIsNotNone(strap_sw)
        self.assertEqual(ind.samples, tuple(samples))
        self.assertEqual(strap_sw.samples, tuple(samples))


class MalformedPacketTests(unittest.TestCase):
    """Frame-level and R17-inner malformed packet rejection tests."""

    def _valid_frame(self, samples=(1, -2, 3)):
        return build_gen5_frame(build_r17_inner_bytes(samples=list(samples)))

    def test_rejects_bad_sof_and_short_frames(self):
        frame = bytearray(self._valid_frame())
        frame[0] = 0xAB
        self.assertEqual(verify_gen5_frame(bytes(frame)).reason, "no_start_of_frame")
        self.assertIsNone(decode_r17_frame(bytes(frame)))
        self.assertIsNone(decode_strap_mg_ecg_frame(bytes(frame)))

        for length in range(0, 13):
            self.assertFalse(verify_gen5_frame(bytes(self._valid_frame()[:length])).ok)
            self.assertIsNone(decode_r17_frame(bytes(self._valid_frame()[:length])))
            self.assertIsNone(decode_strap_mg_ecg_frame(bytes(self._valid_frame()[:length])))

    def test_rejects_corrupted_header_crc16_and_payload_crc32(self):
        f1 = bytearray(self._valid_frame())
        f1[6] ^= 0x01
        self.assertEqual(verify_gen5_frame(bytes(f1)).reason, "header_checksum_mismatch")
        self.assertIsNone(decode_r17_frame(bytes(f1)))
        self.assertIsNone(decode_strap_mg_ecg_frame(bytes(f1)))

        f2 = bytearray(self._valid_frame())
        f2[-1] ^= 0x80
        self.assertEqual(verify_gen5_frame(bytes(f2)).reason, "payload_crc_mismatch")
        self.assertIsNone(decode_r17_frame(bytes(f2)))
        self.assertIsNone(decode_strap_mg_ecg_frame(bytes(f2)))

        f3 = bytearray(self._valid_frame())
        f3[34] ^= 0x01  # flips sample byte without updating CRC32
        self.assertEqual(verify_gen5_frame(bytes(f3)).reason, "payload_crc_mismatch")
        self.assertIsNone(decode_r17_frame(bytes(f3)))
        self.assertIsNone(decode_strap_mg_ecg_frame(bytes(f3)))

    def test_rejects_length_mismatch_trailing_bytes_and_unaligned_declared(self):
        frame = self._valid_frame()
        self.assertEqual(verify_gen5_frame(frame + b"\x00").reason, "length_mismatch")
        self.assertIsNone(decode_r17_frame(frame + b"\x00"))
        self.assertIsNone(decode_strap_mg_ecg_frame(frame + b"\x00"))

        self.assertEqual(verify_gen5_frame(frame[:-1]).reason, "length_mismatch")
        self.assertIsNone(decode_r17_frame(frame[:-1]))
        self.assertIsNone(decode_strap_mg_ecg_frame(frame[:-1]))

        unaligned = build_gen5_frame(build_r17_inner_bytes(samples=[1], total_len=28)[:-1], pad_to_4=False)
        self.assertEqual(verify_gen5_frame(unaligned).reason, "unaligned_declared_length")
        self.assertIsNone(decode_r17_frame(unaligned))
        self.assertIsNone(decode_strap_mg_ecg_frame(unaligned))

    def test_rejects_wrong_packet_type_revision_and_sample_count_bounds(self):
        for pt in (0, 35, 36, 40, 48, 49, 51):
            f = build_gen5_frame(build_r17_inner_bytes(samples=[1], packet_type=pt))
            self.assertIsNone(decode_r17_frame(f, allow_stored=True))
            self.assertIsNone(decode_strap_mg_ecg_frame(f))

        for rev in (0, 16, 18, 21, 22, 26, 255):
            f = build_gen5_frame(build_r17_inner_bytes(samples=[1], revision=rev))
            self.assertIsNone(decode_r17_frame(f))
            self.assertIsNone(decode_strap_mg_ecg_frame(f))

        for bad_count in (101, 102, 500, 65535):
            f = build_gen5_frame(build_r17_inner_bytes(samples=[], declared_count=bad_count))
            self.assertIsNone(decode_r17_frame(f))
            self.assertIsNone(decode_strap_mg_ecg_frame(f))

        # Truncated fixed headers (0..25 bytes) and off-by-one sample byte truncation
        full = build_r17_inner_bytes(samples=[1, 2, 3], total_len=32)
        for cut in range(0, 26):
            self.assertIsNone(decode_r17_inner(full[:cut]))
        short_sample = build_r17_inner_bytes(samples=[1, 2, 3], declared_count=4, total_len=33)
        self.assertIsNone(decode_r17_inner(short_sample))


class FirmwareVariationTests(unittest.TestCase):
    """Observed WHOOP MG firmware variations, unknown codes, and session edges."""

    def test_direction_markers_both_pass_crc_and_decode(self):
        inner = build_r17_inner_bytes(samples=[12, -34])
        for direction in (GEN5_DIR_INBOUND, GEN5_DIR_OUTBOUND):
            frame = build_gen5_frame(inner, direction=direction)
            chk = verify_gen5_frame(frame)
            self.assertTrue(chk.ok)
            self.assertEqual(chk.direction, direction)
            self.assertEqual(decode_r17_frame(frame).samples, (12, -34))

    def test_unknown_enums_and_high_flag_bits_preserved_raw(self):
        inner = build_r17_inner_bytes(
            samples=[7],
            header_secondary=0x80,
            quality=77,
            flags=0xA5,  # bits 0,2 + unknown high bits 0xA0
            result=200,
            s2_state=9,
            progress=150,
            unreadable=0x95,  # bits 0,2 + unknown high bits 0x90
            reserved=0x3C,
        )
        pkt = decode_r17_frame(build_gen5_frame(inner))
        self.assertIsNotNone(pkt)
        self.assertEqual(pkt.header_secondary, 0x80)
        self.assertEqual(pkt.status.quality_raw, 77)
        self.assertEqual(pkt.status.signal_quality_label, "unknown")
        self.assertTrue(pkt.status.entering_state_1)
        self.assertFalse(pkt.status.current_state_1)
        self.assertTrue(pkt.status.transition_1_to_2)
        self.assertFalse(pkt.status.presence)
        self.assertEqual(pkt.status.unknown_flag_bits, 0xA0)
        self.assertIsNone(pkt.status.arrhythmia_result_name)
        self.assertEqual(pkt.status.result_raw, 200)
        self.assertIsNone(pkt.status.progress_percent)
        self.assertEqual(pkt.status.progress_raw, 150)
        self.assertFalse(pkt.status.is_terminal)
        self.assertFalse(pkt.status.is_invalid)
        self.assertEqual(
            pkt.status.unreadable_reasons,
            ["low_amplitude", "unstable_signal", "unknown_bits_0x90"],
        )
        self.assertEqual(pkt.status.reserved, 0x3C)

    def test_session_lifecycle_flags_terminal_abort_and_delayed_variability(self):
        # Pre-contact, active, restart-needed (s2_one cleared while active), terminal, abort
        pre = decode_r17_frame(build_gen5_frame(build_r17_inner_bytes(
            samples=[0] * 10, header_secondary=0x80, flags=0x00, progress=0, s2_state=0, variability=0xFFFF
        )))
        active = decode_r17_frame(build_gen5_frame(build_r17_inner_bytes(
            samples=[10] * 100, flags=0x0A, progress=42, s2_state=1, variability=0xFFFF
        )))
        restart_cond = decode_r17_frame(build_gen5_frame(build_r17_inner_bytes(
            samples=[10] * 100, flags=0x08, progress=45, s2_state=1, variability=0xFFFF
        )))
        term = decode_r17_frame(build_gen5_frame(build_r17_inner_bytes(
            samples=[10] * 100, flags=0x0C, result=1, s2_state=2, progress=100, average_hr=77, live_hr=78, variability=0xFFFF
        )))
        post_grace = decode_r17_frame(build_gen5_frame(build_r17_inner_bytes(
            samples=[10] * 100, flags=0x08, result=1, s2_state=2, progress=100, average_hr=77, live_hr=78, variability=44
        )))
        aborted = decode_r17_frame(build_gen5_frame(build_r17_inner_bytes(
            samples=[0] * 5, flags=0x08, progress=255, s2_state=1
        )))

        self.assertFalse(pre.status.presence)
        self.assertEqual(pre.header_secondary, 0x80)
        self.assertTrue(active.status.presence and active.status.current_state_1)
        self.assertTrue(restart_cond.status.presence and not restart_cond.status.current_state_1)
        self.assertTrue(term.status.is_terminal and term.status.transition_1_to_2)
        self.assertIsNone(term.status.variability_raw)
        self.assertEqual(post_grace.status.variability_raw, 44)
        self.assertTrue(aborted.status.is_invalid and not aborted.status.is_terminal)

    def test_variable_length_and_extended_firmware_tail_preserved(self):
        # 26-byte status-only packet, 124-byte 49-sample packet, and 244-byte extended packet
        p26 = decode_r17_frame(build_gen5_frame(build_r17_inner_bytes(samples=[], total_len=26)))
        p124 = decode_r17_frame(build_gen5_frame(build_r17_inner_bytes(samples=[3] * 49, total_len=124)))
        ext_tail = bytes(range(16))
        p244 = decode_r17_frame(
            build_gen5_frame(build_r17_inner_bytes(samples=[1] * 100, total_len=244, tail_bytes=b"\x00\x00" + ext_tail))
        )
        self.assertEqual((p26.sample_count, len(p26.tail)), (0, 2))  # padded from 26 -> 28 by pad4
        self.assertEqual((p124.sample_count, len(p124.tail)), (49, 0))
        self.assertEqual((p244.sample_count, p244.tail[-16:]), (100, ext_tail))


class VariabilityFieldInvestigationTests(unittest.TestCase):
    """Investigate inner[21:23] scale and relationship to RR-derived RMSSD."""

    def test_sentinel_0xffff_vs_zero_and_max_non_sentinel(self):
        unavail = decode_r17_frame(build_gen5_frame(build_r17_inner_bytes(samples=[1], variability=0xFFFF)))
        zero = decode_r17_frame(build_gen5_frame(build_r17_inner_bytes(samples=[1], variability=0)))
        max_val = decode_r17_frame(build_gen5_frame(build_r17_inner_bytes(samples=[1], variability=0xFFFE)))
        self.assertIsNone(unavail.status.variability_raw)
        self.assertEqual(zero.status.variability_raw, 0)
        self.assertEqual(max_val.status.variability_raw, 0xFFFE)

    def test_waveform_rms_diff_is_dimensionally_distinct_from_rr_rmssd(self):
        # Constant RR = 800 ms (75 bpm) over 30 beats -> true RR RMSSD is exactly 0.0 ms.
        constant_rr = [800] * 30
        self.assertEqual(rr_rmssd_ms(constant_rr), 0.0)

        # Yet a synthetic 100 Hz ECG waveform generated from those zero-HRV beats
        # has huge non-zero successive sample differences whenever a QRS lands in the
        # 30-sample (0.30 s) tail window, and scales linearly with ECG voltage gain.
        ecg_1x = synthesize_ecg_from_rr(constant_rr, r_peak_uv=1000)
        ecg_2x = synthesize_ecg_from_rr(constant_rr, r_peak_uv=2000)

        # Find a 30-sample slice containing a QRS complex (representing one 0.30 s tail)
        qrs_slice_1x = ecg_1x[50:85]  # spans t=0.50s..0.85s, covering beat at t=0.80s
        qrs_slice_2x = ecg_2x[50:85]
        rsd_1x = waveform_rms_successive_diff(qrs_slice_1x[-30:])
        rsd_2x = waveform_rms_successive_diff(qrs_slice_2x[-30:])

        self.assertIsNotNone(rsd_1x)
        self.assertGreater(2.0 * rsd_1x, 100.0)
        self.assertAlmostEqual(rsd_2x / rsd_1x, 2.0, delta=0.01)

        # Now vary RR (800, 860, 780, 840... -> true RMSSD > 50 ms) but inspect a flat
        # inter-beat baseline segment: waveform RMSD is 0 while RR RMSSD is > 50 ms.
        variable_rr = [800, 860, 780, 840] * 5
        self.assertGreater(rr_rmssd_ms(variable_rr), 50.0)
        ecg_var = synthesize_ecg_from_rr(variable_rr, r_peak_uv=1000)
        baseline_slice = ecg_var[10:40]  # 0.10s..0.40s, strictly before first R-peak at 0.80s
        self.assertEqual(waveform_rms_successive_diff(baseline_slice), 0.0)

    def test_swift_half_away_from_zero_rounding_at_exact_half(self):
        self.assertEqual(swift_round_half_away_from_zero(2.5), 3)
        self.assertEqual(round(2.5), 2)


class VerifiedDiscrepancyRegressionTests(unittest.TestCase):
    """Pin every verified discrepancy with byte offsets and reproducible probes."""

    def test_verify_all_discrepancies_reports_all_six_known_divergences(self):
        rows = verify_all_discrepancies()
        codes = {code: (offsets, ok) for code, offsets, ok, _ in rows}
        self.assertEqual(
            set(codes),
            {
                "D1_ALIGNMENT_BYTES_REJECTED",
                "D2_FIXED_228_LENGTH_REJECTS_VALID_SHORT_OR_LONG",
                "D3_STORED_TYPE47_WITHOUT_ALLOW_GATE",
                "D4_DROPPED_HEADER_AND_TAIL_FIELDS",
                "D5_FRAMING_PY_ACCEPTS_REV2_AND_TRAILING_BYTES",
                "D6_ROUNDING_HALF_TO_EVEN_VS_AWAY_FROM_ZERO",
            },
        )
        for code, (_, ok) in codes.items():
            if code in (
                "D4_DROPPED_HEADER_AND_TAIL_FIELDS",
                "D5_FRAMING_PY_ACCEPTS_REV2_AND_TRAILING_BYTES",
                "D6_ROUNDING_HALF_TO_EVEN_VS_AWAY_FROM_ZERO",
            ):
                self.assertTrue(ok, f"Expected discrepancy {code} to be resolved")
            else:
                self.assertFalse(ok, f"Expected discrepancy {code} to reproduce")

        # CLI --repro-discrepancies exits non-zero while intentional compat guards (D1..D3) remain
        self.assertEqual(parity_cli_main(["--repro-discrepancies"]), 1)

    @unittest.expectedFailure
    def test_repro_d1_nonzero_alignment_bytes_at_inner_226_228(self):
        inner = bytearray(build_r17_inner_bytes(samples=[10, -20, 30]))
        inner[226:228] = b"\x7F\x7F"
        frame = build_gen5_frame(bytes(inner))
        self.assertEqual(
            decode_r17_frame(frame) is not None,
            decode_strap_mg_ecg_frame(frame) is not None,
        )

    @unittest.expectedFailure
    def test_repro_d2_compact_124_byte_r17_packet(self):
        frame = build_gen5_frame(build_r17_inner_bytes(samples=[5] * 49, total_len=124))
        self.assertEqual(
            decode_r17_frame(frame) is not None,
            decode_strap_mg_ecg_frame(frame) is not None,
        )

    @unittest.expectedFailure
    def test_repro_d3_type47_stored_requires_allow_stored(self):
        frame = build_gen5_frame(build_r17_inner_bytes(samples=[1, 2], packet_type=R17_PACKET_TYPE_STORED))
        self.assertEqual(
            decode_r17_frame(frame, allow_stored=False) is not None,
            decode_strap_mg_ecg_frame(frame) is not None,
        )

    def test_repro_d4_header_sequence_and_timestamp_retained(self):
        frame = build_gen5_frame(build_r17_inner_bytes(samples=[1, 2], sequence=23940969))
        ind = decode_r17_frame(frame)
        strap = decode_strap_mg_ecg_frame(frame)
        self.assertEqual(getattr(strap, "sequence", None), ind.sequence)

    def test_repro_d5_framing_py_rejects_format_rev2_and_trailing_bytes(self):
        frame = build_gen5_frame(build_r17_inner_bytes(samples=[1]), format_byte=0x02)
        self.assertEqual(
            whoop_py_parse_frame(frame) is not None,
            decode_strap_gen5_frame(frame) is not None,
        )

    def test_repro_d6_variability_candidate_rounding_parity_at_half(self):
        from whoop.research_r17_ecg import parse_r17, variability_candidate

        samples = [0] * 16 + [5]  # 2 * sqrt(25 / 16) = 2.5
        for raw, expected in ((3, True), (2, False)):
            inner = build_r17_inner_bytes(samples=samples, variability=raw)
            strap_sw = decode_strap_mg_ecg_inner(inner)
            packet = parse_r17(inner)
            native = strap_variability_candidate(strap_sw, window=17, scale=2.0)
            python = variability_candidate(packet, window=17, scale=2.0)
            self.assertEqual(python.candidate_value, 2.5)
            self.assertEqual(python.matches, expected)
            self.assertEqual(native.matches, python.matches)
        self.assertIsNone(variability_candidate(packet, window=18).candidate_value)
        self.assertIsNone(variability_candidate(packet, scale=float("inf")).candidate_value)


if __name__ == "__main__":
    unittest.main()
