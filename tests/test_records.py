"""Decoder tests anchored to a real WHOOP MG capture (firmware 50.43.2.0)."""

import struct
import unittest

from whoop.records import (
    V18,
    V20,
    V20_INNER_LEN,
    V20DrainQuality,
    V22,
    V22_INNER_LEN,
    V26,
    V26_DELTA_OFFSET,
    V26_SAMPLE_COUNT,
    decode_record,
    decode_spo2_candidate,
    decode_v18,
    decode_v20,
    decode_v21,
    decode_v21_with_reason,
    decode_v22,
    decode_v26,
    parse_header,
)

# v18 record captured from a real MG, CRC-validated on arrival.
REAL_V18 = bytes.fromhex(
    "2f1280f656e501af8bf16a707d005e00000000000000000002715408045e0000"
    "c52ccaf1409a593f3dd723c33d5c8b5b3ff603780066060010000000003b014e"
    "01080d400b010c060c0100000000000000000000000000000000000000000000"
    "01008e578080000000fba96bbf000000"
)

# v26 optical waveform from the same capture, one of 40 contiguous seconds.
REAL_V26 = bytes.fromhex(
    "2f1a800f5ce501c396f16aae670100719205008e006d0094009c009100efff12"
    "ffeefecafe22ffa1fffeff2800aaff99ffbaffe0ffb5ff28001e0023004a006b"
    "0080000085de3b500a000100"
)


class TestHeader(unittest.TestCase):
    def test_real_header(self):
        header = parse_header(REAL_V18)
        self.assertIsNotNone(header)
        self.assertEqual(header.version, V18)
        self.assertEqual(header.flags, 0x80)
        self.assertEqual(header.record_index, 31807222)
        self.assertEqual(header.unix, 1794214831)
        self.assertEqual(header.subsec_q15, 32112)
        self.assertEqual(header.ppg_sample_rate_hz, 25)
        self.assertAlmostEqual(header.timestamp, 1794214831 + 32112 / 32768.0, places=6)

    def test_flags_bit7_selects_ppg_rate(self):
        low = bytearray(REAL_V18)
        low[2] = 0x00
        self.assertEqual(parse_header(bytes(low)).ppg_sample_rate_hz, 50)

    def test_rejects_non_historical(self):
        self.assertIsNone(parse_header(b"\x28\x12\x80" + b"\x00" * 20))

    def test_rejects_short(self):
        self.assertIsNone(parse_header(b"\x2f\x12"))


class TestV18AuxiliaryDiagnostics(unittest.TestCase):
    def test_firmware_status_words_from_real_decoder(self):
        from dataclasses import replace
        frame = bytearray(REAL_V18)
        struct.pack_into("<II", frame, 24, 0xA0000140, 0x11223344)
        frame[74] = 98
        frame[97:102] = bytes((255, 180, 182, 128, 35))
        sample = decode_v18(bytes(frame))
        self.assertEqual(sample.sigproc_status_word_raw, 0xA0000140)
        self.assertEqual(sample.sigproc_second_status_word_raw, 0x11223344)
        self.assertEqual(sample.sigproc_sleep_code_raw, 1)
        self.assertEqual(sample.sigproc_signal_byte_raw, 255)
        self.assertEqual((sample.quantized_optical_b_raw, sample.quantized_optical_a_raw), (180, 182))
        self.assertTrue(sample.spo2_reference_98_ambiguous)
        self.assertEqual(sample.spo2_candidate_pct, 98)
        self.assertIsNone(sample.available_psnr_b)
        self.assertEqual(sample.available_psnr_a, 35)
        self.assertEqual(sample.heart_rate, decode_v18(REAL_V18).heart_rate)
        self.assertEqual(sample.rr_intervals_ms, decode_v18(REAL_V18).rr_intervals_ms)

        for auxiliary in (None, (), (0,) * 11, (0,) * 13):
            legacy = replace(sample, auxiliary_diagnostic_bytes=auxiliary)
            self.assertIsNone(legacy.sigproc_status_word_raw)
            self.assertIsNone(legacy.sigproc_second_status_word_raw)
            self.assertIsNone(legacy.sigproc_signal_byte_raw)
        for invalid in (None, -1, 256):
            self.assertIsNone(replace(sample, cardiac_flags=invalid).sigproc_status_word_raw)
        self.assertIsNone(replace(sample, spo2_candidate_raw=None).spo2_reference_98_ambiguous)

    def test_reference_counter_source_and_hold_bits(self):
        frame = bytearray(REAL_V18)
        frame[28], frame[73], frame[56] = 0x60, 0xC0, 0x10
        struct.pack_into("<H", frame, 49, 12)
        struct.pack_into("<H", frame, 53, 99)
        sample = decode_v18(bytes(frame))
        self.assertEqual(sample.hardware_step_counter_candidate, 99)
        self.assertEqual(sample.software_step_counter_candidate, 12)
        self.assertEqual(sample.step_motion_counter, 12)
        self.assertFalse(sample.ir_source_selected)
        self.assertTrue(sample.alternate_source_hold_bit)
        self.assertEqual(sample.quality_bit6_raw, 1)
        self.assertEqual(sample.additional_state_raw, 3)
        frame[56] = 0
        self.assertIsNone(decode_v18(bytes(frame)).hardware_step_counter_candidate)
        struct.pack_into("<H", frame, 53, 0)
        self.assertEqual(decode_v18(bytes(frame)).hardware_step_counter_candidate, 12)
        self.assertIsNone(decode_v18(bytes(frame)).software_step_counter_candidate)

    def test_raw_fields_and_sentinel_without_changing_metrics(self):
        frame = bytearray(REAL_V18)
        frame[24], frame[26], frame[27] = 7, 22, 33
        frame[30:32] = b"\x34\x12"
        frame[32] = 193
        frame[53:55] = b"\xfe\x12"
        frame[56] = 0x10
        frame[97:102] = bytes((3, 77, 99, 128, 246))
        old = decode_v18(REAL_V18)
        value = decode_v18(bytes(frame))
        self.assertEqual(value.auxiliary_byte(24), 7)
        self.assertEqual(value.auxiliary_byte(26), 22)
        self.assertEqual(value.auxiliary_byte(27), 33)
        self.assertEqual(value.packed_rr_raw, 0x1234)
        self.assertEqual(value.cardiac_status_raw, 193)
        self.assertEqual(value.alternate_step_counter_raw, 0x12FE)
        self.assertIs(value.step_override_candidate, True)
        self.assertEqual(value.auxiliary_byte(97), 3)
        self.assertEqual(value.photodiode_mean_b_raw, 77)
        self.assertEqual(value.photodiode_mean_a_raw, 99)
        self.assertEqual(value.psnr_b, -128)
        self.assertIsNone(value.available_psnr_b)
        self.assertEqual(value.available_psnr_a, -10)
        self.assertEqual(value.heart_rate, old.heart_rate)
        self.assertEqual(value.rr_intervals_ms, old.rr_intervals_ms)
        self.assertEqual(value.step_motion_counter, old.step_motion_counter)
        frame[56] = 255
        self.assertIsNone(decode_v18(bytes(frame)).step_override_candidate)
        self.assertIsNone(decode_v18(bytes(frame[:109])).auxiliary_diagnostic_bytes)


class TestSpo2Candidate(unittest.TestCase):
    def test_in_band_values_are_candidates(self):
        for raw in (70, 95, 100):
            self.assertEqual(decode_spo2_candidate(raw), (raw, "pct"))

    def test_absent_values(self):
        self.assertEqual(decode_spo2_candidate(0), (None, "absent"))
        self.assertEqual(decode_spo2_candidate(None), (None, "absent"))

    def test_bit_seven_is_a_saturation_sentinel(self):
        for raw in (0x80, 0xA0, 0xFF):
            self.assertEqual(decode_spo2_candidate(raw), (None, "saturated"))

    def test_other_nonzero_values_are_diagnostic(self):
        for raw in (1, 65, 69, 101, 127):
            self.assertEqual(decode_spo2_candidate(raw), (None, "diagnostic"))

    def test_decode_v18_carries_the_candidate(self):
        frame = bytearray(REAL_V18)
        frame[74] = 96
        sample = decode_v18(bytes(frame))
        self.assertEqual(sample.spo2_candidate_raw, 96)
        self.assertEqual(sample.spo2_candidate_pct, 96)
        self.assertEqual(sample.spo2_candidate_status, "pct")

    def test_decode_v18_never_promotes_a_sentinel_to_a_value(self):
        frame = bytearray(REAL_V18)
        frame[74] = 0x80
        sample = decode_v18(bytes(frame))
        self.assertEqual(sample.spo2_candidate_raw, 0x80)
        self.assertIsNone(sample.spo2_candidate_pct)
        self.assertEqual(sample.spo2_candidate_status, "saturated")


class TestOpticalSourceDiagnostics(unittest.TestCase):
    """Non-destructive bitfield views of inner[28]; never gate HR/RR."""

    def test_real_record_counter_and_source(self):
        sample = decode_v18(REAL_V18)
        # inner[28] == 0x04 on the real capture: counter 4, green source.
        self.assertEqual(sample.hr_quality_flags, 0x04)
        self.assertEqual(sample.hr_quality_counter, 4)
        self.assertFalse(sample.ir_source_selected)

    def test_ir_source_bit_is_bit_four(self):
        frame = bytearray(REAL_V18)
        frame[28] = 0x15  # bit 4 set, low nibble 5
        sample = decode_v18(bytes(frame))
        self.assertEqual(sample.hr_quality_counter, 5)
        self.assertTrue(sample.ir_source_selected)

    def test_absent_when_quality_byte_missing(self):
        # hr_quality_flags is only decoded when len(inner) > 28; a truncated
        # record must report None rather than a fabricated counter of 0.
        sample = decode_v18(REAL_V18)
        object.__setattr__(sample, "hr_quality_flags", None)
        self.assertIsNone(sample.hr_quality_counter)
        self.assertIsNone(sample.ir_source_selected)


class TestV18(unittest.TestCase):
    def test_temperature_sentinels_and_measured_stillness(self):
        for raw in (-32768, 32767, 0, -5000):
            frame = bytearray(REAL_V18)
            struct.pack_into("<h", frame, 65, raw)
            struct.pack_into("<f", frame, 33, 0.0)
            sample = decode_v18(bytes(frame))
            self.assertIsNone(sample.skin_temp_c)
            self.assertTrue(sample.wearing)

        frame = bytearray(REAL_V18)
        struct.pack_into("<h", frame, 65, 2150)
        struct.pack_into("<f", frame, 33, 0.0)
        sample = decode_v18(bytes(frame))
        self.assertFalse(sample.wearing)
        struct.pack_into("<f", frame, 33, 99.0)
        sample = decode_v18(bytes(frame))
        self.assertIsNone(sample.dynamic_accel_g)
        self.assertTrue(sample.wearing)
        # Previously decoded archive values must not imply off-wrist.
        from dataclasses import replace
        self.assertTrue(replace(sample, skin_temp_c=-50, dynamic_accel_g=0).wearing)

    def test_real_record_fields(self):
        sample = decode_v18(REAL_V18)
        self.assertIsNotNone(sample)
        self.assertEqual(sample.heart_rate, 94)
        self.assertTrue(sample.wearing)
        self.assertEqual(sample.rr_intervals_ms, [])
        self.assertAlmostEqual(sample.skin_temp_c, 33.36, places=2)
        self.assertAlmostEqual(sample.temp_aux1_c, 31.5, places=2)
        self.assertAlmostEqual(sample.temp_aux2_c, 33.4, places=2)
        self.assertEqual(sample.step_motion_counter, 1014)
        self.assertEqual(sample.step_cadence, 120)
        self.assertEqual(sample.sleep_state_byte, 1)
        self.assertEqual(sample.sleep_state, 0)
        self.assertAlmostEqual(sample.signal_quality_log_variance, -0.9206, places=4)
        self.assertIsNotNone(sample.gravity_g)
        self.assertAlmostEqual(sample.gravity_g[0], 0.0468, places=3)
        self.assertAlmostEqual(sample.gravity_g[1], 0.0952, places=3)
        self.assertAlmostEqual(sample.gravity_g[2], 0.8576, places=3)

    def test_dispatch_via_decode_record(self):
        self.assertIsNotNone(decode_record(REAL_V18))

    def test_implausible_hr_zeroes_only_hr(self):
        # One artefact bpm must not discard the second's temperature and motion.
        bad = bytearray(REAL_V18)
        bad[14] = 250
        sample = decode_v18(bytes(bad))
        self.assertIsNotNone(sample)
        self.assertEqual(sample.heart_rate, 0)
        self.assertFalse(sample.wearing)
        self.assertAlmostEqual(sample.skin_temp_c, 33.36, places=2)
        self.assertEqual(sample.step_motion_counter, 1014)

    def test_implausible_rr_is_dropped_not_the_record(self):
        bad = bytearray(REAL_V18)
        bad[15] = 1
        bad[16:18] = (50).to_bytes(2, "little", signed=True)  # below MIN_RR_MS
        sample = decode_v18(bytes(bad))
        self.assertIsNotNone(sample)
        self.assertEqual(sample.rr_intervals_ms, [])
        self.assertEqual(sample.heart_rate, 94)

    def test_plausible_rr_is_accepted(self):
        good = bytearray(REAL_V18)
        good[15] = 2
        good[16:18] = (800).to_bytes(2, "little", signed=True)
        good[18:20] = (820).to_bytes(2, "little", signed=True)
        sample = decode_v18(bytes(good))
        self.assertEqual(sample.rr_intervals_ms, [800, 820])

    def test_rr_count_up_to_four_is_accepted(self):
        good = bytearray(REAL_V18)
        good[15] = 4
        for i in range(4):
            good[16 + 2 * i : 18 + 2 * i] = (700 + i * 10).to_bytes(2, "little", signed=True)
        sample = decode_v18(bytes(good))
        self.assertEqual(sample.rr_intervals_ms, [700, 710, 720, 730])

    def test_rr_nonzero_unused_bytes_preserve_declared_intervals(self):
        # Issue #171: bytes beyond the declared count are not declared beats.
        # The framing layer validates the CRC; opaque trailing bytes must not
        # cause valid 800ms and 820ms intervals to be discarded.
        record = bytearray(REAL_V18)
        record[15] = 2
        record[16:18] = (800).to_bytes(2, "little", signed=True)
        record[18:20] = (820).to_bytes(2, "little", signed=True)
        record[22] = 0xAA  # Undeclared slot (bytes 20..<24)
        sample = decode_v18(bytes(record))
        self.assertEqual(sample.rr_intervals_ms, [800, 820])

    def test_rr_count_above_four_is_ignored(self):
        bad = bytearray(REAL_V18)
        bad[15] = 9
        self.assertEqual(decode_v18(bytes(bad)).rr_intervals_ms, [])

    def test_wrong_version_rejected(self):
        other = bytearray(REAL_V18)
        other[1] = 20
        self.assertIsNone(decode_v18(bytes(other)))

    def test_truncated_record_rejected(self):
        self.assertIsNone(decode_v18(REAL_V18[:60]))

    def test_out_of_range_accel_dropped_only(self):
        bad = bytearray(REAL_V18)
        bad[37:41] = struct.pack("<f", 99.0)  # beyond +/-16 g
        sample = decode_v18(bytes(bad))
        self.assertIsNotNone(sample)
        self.assertIsNone(sample.gravity_g)
        self.assertEqual(sample.heart_rate, 94)

    def test_sleep_state_is_only_bits_four_and_five(self):
        for byte, expected in ((0x00, 0), (0x10, 1), (0x20, 2), (0x30, 3), (0xFF, 3), (0xCF, 0)):
            with self.subTest(byte=byte):
                record = bytearray(REAL_V18)
                record[73] = byte
                sample = decode_v18(bytes(record))
                self.assertEqual(sample.sleep_state_byte, byte)
                self.assertEqual(sample.sleep_state, expected)

    def test_signal_quality_has_no_physical_clamp(self):
        # A log variance is unbounded, unlike the accelerometer fields. Clamping
        # it to the range seen in one capture would silently drop real seconds.
        for value in (-40.0, -0.5, 0.0, 12.5):
            with self.subTest(value=value):
                record = bytearray(REAL_V18)
                record[105:109] = struct.pack("<f", value)
                self.assertAlmostEqual(
                    decode_v18(bytes(record)).signal_quality_log_variance, value, places=3
                )

    def test_non_finite_signal_quality_dropped_only(self):
        for value in (float("nan"), float("inf"), float("-inf")):
            with self.subTest(value=value):
                record = bytearray(REAL_V18)
                record[105:109] = struct.pack("<f", value)
                sample = decode_v18(bytes(record))
                self.assertIsNotNone(sample)
                self.assertIsNone(sample.signal_quality_log_variance)
                self.assertEqual(sample.heart_rate, 94)
                self.assertEqual(sample.sleep_state, 0)

    def test_valid_rr_survives_when_byte_28_bit_7_is_unset(self):
        # Issue #126: In real physical WHOOP captures, byte 28 bit 7 is unset
        # for 100% of samples while valid RR is present. Never gate RR on bit 7.
        record = bytearray(REAL_V18)
        record[28] = 0x0E  # bit 7 unset
        record[15] = 2
        record[16:18] = (818).to_bytes(2, "little", signed=True)
        record[18:20] = (780).to_bytes(2, "little", signed=True)
        record[20:24] = b"\x00\x00\x00\x00"
        sample = decode_v18(bytes(record))
        self.assertIsNotNone(sample)
        self.assertEqual(sample.hr_quality_flags, 14)
        self.assertEqual(sample.rr_intervals_ms, [818, 780])

    def test_psnr_unavailable_does_not_reject_sample(self):
        record = bytearray(REAL_V18)
        record[100] = 0x80  # -128
        record[101] = 0x80  # -128
        sample = decode_v18(bytes(record))
        self.assertIsNotNone(sample)
        self.assertEqual(sample.heart_rate, 94)
        self.assertEqual(sample.psnr_b, -128)
        self.assertEqual(sample.psnr_a, -128)

        self.assertEqual((sample.optical_raw_b, sample.optical_raw_a), (128, 128))

        record[100] = 0x1E
        record[101] = 0xF6
        sample_valid = decode_v18(bytes(record))
        self.assertEqual((sample_valid.psnr_b, sample_valid.psnr_a), (30, -10))
        self.assertEqual((sample_valid.optical_raw_b, sample_valid.optical_raw_a), (30, 246))
        self.assertEqual(sample_valid.rr_intervals_ms, sample.rr_intervals_ms)

    def test_tabletop_stillness_and_cold_temp_rejected_as_off_wrist(self):
        # Spurious optical HR (45 bpm) on cold tabletop (21.5C) with 0 motion must not be wearing
        record = bytearray(REAL_V18)
        record[14] = 45
        # Set skin temp to 21.5C (2150 in scale 100)
        record[65:67] = (2150).to_bytes(2, "little", signed=True)
        # Set dynamic accel to 0.001 g
        import struct
        record[33:37] = struct.pack("<f", 0.001)
        sample = decode_v18(bytes(record))
        self.assertIsNotNone(sample)
        self.assertFalse(sample.wearing, "Tabletop stillness and cold ambient temperature must be rejected as off-wrist")


class TestV26(unittest.TestCase):
    def test_real_record_fields(self):
        wave = decode_v26(REAL_V26)
        self.assertIsNotNone(wave)
        self.assertEqual(wave.header.version, V26)
        self.assertEqual(wave.unix, 1794217667)
        self.assertEqual(wave.header.record_index, 31808527)
        self.assertEqual(wave.header.subsec_q15, 26542)
        self.assertEqual(wave.sample_rate_hz, 25)
        self.assertFalse(wave.saturated)
        self.assertEqual(len(wave.samples), V26_SAMPLE_COUNT)
        self.assertEqual(wave.samples[0], 365169)
        self.assertEqual(wave.samples[-1], 364799)
        self.assertAlmostEqual(wave.dynamic_accel_g, 0.00679076, places=6)
        self.assertEqual(wave.channel_state, 2640)
        self.assertEqual(wave.morphology_pass, 1)
        self.assertTrue(wave.is_clean_25hz_waveform)
        self.assertEqual(wave.approximate_codes, tuple(wave.samples))
        self.assertEqual(len(wave.raw_deltas), 24)
        self.assertEqual(wave.anchor_bits_raw, 365169)

    def test_one_record_is_exactly_one_second_at_25_hz(self):
        # 25 samples at the flagged 25 Hz is what makes v26 a 1 Hz record stream.
        self.assertEqual(decode_v26(REAL_V26).duration_s, 1.0)

    def test_flag_clear_means_50_hz_and_half_a_second(self):
        fast = bytearray(REAL_V26)
        fast[2] = 0x00
        wave = decode_v26(bytes(fast))
        self.assertEqual(wave.sample_rate_hz, 50)
        self.assertEqual(wave.duration_s, 0.5)

    def test_every_step_equals_the_stored_delta(self):
        wave = decode_v26(REAL_V26)
        for i in range(V26_SAMPLE_COUNT - 1):
            delta = struct.unpack_from("<h", REAL_V26, V26_DELTA_OFFSET + 2 * i)[0]
            self.assertEqual(wave.samples[i + 1] - wave.samples[i], delta)

    def test_deltas_are_not_the_samples(self):
        # Reading the block as raw samples is the mistake that hid the encoding:
        # the anchor is ~365k while the deltas are tiny signed steps.
        wave = decode_v26(REAL_V26)
        raw = list(struct.unpack_from("<24h", REAL_V26, V26_DELTA_OFFSET))
        self.assertNotEqual(wave.samples[1:], raw)
        self.assertGreater(min(wave.samples), 300000)
        self.assertLess(max(abs(d) for d in raw), 1000)

    def test_negative_anchor_is_sign_extended_from_20_bits(self):
        negative = bytearray(REAL_V26)
        negative[15:19] = struct.pack("<i", (1 << 20) - 1)
        self.assertEqual(decode_v26(bytes(negative)).samples[0], -1)

    def test_positive_anchor_below_the_sign_bit_is_unchanged(self):
        positive = bytearray(REAL_V26)
        positive[15:19] = struct.pack("<i", (1 << 19) - 1)
        self.assertEqual(decode_v26(bytes(positive)).samples[0], 524287)

    def test_saturated_delta_truncates_the_poisoned_tail(self):
        for rail in (-32768, 32767):
            with self.subTest(rail=rail):
                bad = bytearray(REAL_V26)
                bad[V26_DELTA_OFFSET + 2 * 5 : V26_DELTA_OFFSET + 2 * 6] = struct.pack("<h", rail)
                wave = decode_v26(bytes(bad))
                self.assertTrue(wave.saturated)
                # Samples 0..5 survive; the overflowed step and everything after it do not.
                self.assertEqual(len(wave.samples), 6)
                good = decode_v26(REAL_V26)
                self.assertEqual(wave.samples, good.samples[:6])
                self.assertEqual(wave.first_ambiguous_index, 6)
                self.assertEqual(wave.raw_deltas[5], rail)
                self.assertEqual(len(wave.raw_deltas), 24)
                self.assertEqual(len(wave.approximate_codes), 25)
                self.assertFalse(wave.is_clean_25hz_waveform)

    def test_qualified_waveform_excludes_rails_flatline_and_failed_morphology(self):
        raw = bytearray(REAL_V26)
        raw[74] = 0
        self.assertFalse(decode_v26(bytes(raw)).is_clean_25hz_waveform)
        raw[74] = 1
        raw[19:67] = bytes(48)
        self.assertFalse(decode_v26(bytes(raw)).is_clean_25hz_waveform)
        struct.pack_into("<I", raw, 15, 524287)
        struct.pack_into("<24h", raw, 19, *([1] * 24))
        wave = decode_v26(bytes(raw))
        self.assertEqual(wave.rail_code_count, 1)
        self.assertEqual(wave.out_of_range_count, 24)
        self.assertFalse(wave.has_complete_non_rail_codes)
        self.assertFalse(wave.is_clean_25hz_waveform)
        raw[73] = 4
        raw[75] = 0xAA
        wave = decode_v26(bytes(raw))
        self.assertFalse(wave.writer_state_field_compatible)
        self.assertEqual(wave.aligned_tail_byte, 0xAA)

    def test_unsaturated_record_keeps_all_samples(self):
        self.assertEqual(len(decode_v26(REAL_V26).samples), V26_SAMPLE_COUNT)

    def test_out_of_range_accel_dropped_only(self):
        bad = bytearray(REAL_V26)
        bad[67:71] = struct.pack("<f", 99.0)
        wave = decode_v26(bytes(bad))
        self.assertIsNone(wave.dynamic_accel_g)
        self.assertEqual(len(wave.samples), V26_SAMPLE_COUNT)
        self.assertEqual(wave.channel_state, 2640)

    def test_wrong_length_rejected(self):
        self.assertIsNone(decode_v26(REAL_V26[:75]))
        self.assertIsNone(decode_v26(REAL_V26 + b"\x00"))

    def test_wrong_version_rejected(self):
        other = bytearray(REAL_V26)
        other[1] = 18
        self.assertIsNone(decode_v26(bytes(other)))

    def test_not_historical_rejected(self):
        other = bytearray(REAL_V26)
        other[0] = 0x28
        self.assertIsNone(decode_v26(bytes(other)))

    def test_v26_is_not_mixed_into_the_per_second_stream(self):
        self.assertIsNone(decode_record(REAL_V26))


def imu_inner(accel_count=3, gyro_count=3, packet_type=0x2F):
    """Synthetic v21 buffer, written with literal offsets so the test does not
    echo the decoder's own constants back at it."""
    inner = bytearray(1232)
    inner[0] = packet_type
    inner[1] = 21
    inner[2] = 0x80
    struct.pack_into("<I", inner, 3, 4242)
    struct.pack_into("<I", inner, 7, 1_800_000_000)
    struct.pack_into("<H", inner, 11, 16384)  # 0.5 s
    struct.pack_into("<H", inner, 16, accel_count)
    struct.pack_into("<H", inner, 622, gyro_count)
    for i in range(100):
        ax, ay, az = 4096 + i, 2048 + i, -4096 - i  # 1 g, 0.5 g, -1 g at i = 0
        gx, gy, gz = 16384 + i, -8192 - i, 8192 + i
        struct.pack_into("<h", inner, 20 + 2 * i, ax)
        struct.pack_into("<h", inner, 220 + 2 * i, ay)
        struct.pack_into("<h", inner, 420 + 2 * i, az)
        struct.pack_into("<h", inner, 632 + 2 * i, gx)
        struct.pack_into("<h", inner, 832 + 2 * i, gy)
        struct.pack_into("<h", inner, 1032 + 2 * i, gz)
    return bytes(inner)


class TestV21(unittest.TestCase):
    def test_counts_and_timing(self):
        buffer = decode_v21(imu_inner())
        self.assertIsNotNone(buffer)
        self.assertEqual(buffer.header.version, 21)
        self.assertEqual(buffer.header.unix, 1_800_000_000)
        self.assertEqual(buffer.accel_count, 3)
        self.assertEqual(buffer.gyro_count, 3)
        self.assertEqual(buffer.sample_rate_hz, 100)
        self.assertAlmostEqual(buffer.duration_s, 0.03, places=6)
        self.assertAlmostEqual(buffer.timestamp_at(0), 1_800_000_000.5, places=6)
        self.assertAlmostEqual(buffer.timestamp_at(2), 1_800_000_000.52, places=6)

    def test_axis_blocks_and_scales(self):
        buffer = decode_v21(imu_inner())
        self.assertAlmostEqual(buffer.accel_g[0][0], 1.0, places=4)
        self.assertAlmostEqual(buffer.accel_g[0][1], 0.5, places=4)
        self.assertAlmostEqual(buffer.accel_g[0][2], -1.0, places=4)
        self.assertAlmostEqual(buffer.gyro_dps[0][0], 1000.0, places=2)
        self.assertAlmostEqual(buffer.gyro_dps[0][1], -500.0, places=2)
        self.assertAlmostEqual(buffer.gyro_dps[0][2], 500.0, places=2)

    def test_sample_index_moves_within_each_block(self):
        buffer = decode_v21(imu_inner())
        self.assertEqual(buffer.accel_g[1][0], round(4097 / 4096, 4))
        self.assertEqual(buffer.gyro_dps[1][2], round(8193 * 2000 / 32768, 2))

    def test_blocks_keep_their_own_declared_length(self):
        # A partly-filled buffer is still a real buffer: the longer block must
        # not be truncated to the shorter one.
        buffer = decode_v21(imu_inner(accel_count=5, gyro_count=2))
        self.assertEqual(buffer.accel_count, 5)
        self.assertEqual(buffer.gyro_count, 2)
        self.assertAlmostEqual(buffer.duration_s, 0.05, places=6)

    def test_v21_preserves_full_metadata_without_guessing_calibration(self):
        original = imu_inner(accel_count=2, gyro_count=1)
        expected = decode_v21(original)
        for route in (0x2B, 0x2F):
            raw = bytearray(original)
            raw[0] = route
            raw[13:20] = bytes.fromhex("a16400020003b7")
            raw[620:632] = bytes.fromhex("6400010005c8ff7f00801234")
            decoded = decode_v21(bytes(raw))
            meta = decoded.raw_metadata
            self.assertEqual(meta.accel_prefix, bytes(raw[13:20]))
            self.assertEqual(meta.gyro_prefix, bytes(raw[620:632]))
            self.assertEqual((meta.imu_peripheral_raw, meta.accel_odr_raw,
                              meta.accel_count_raw, meta.accel_range_raw,
                              meta.accel_flags_raw), (0xa1, 100, 2, 3, 0xb7))
            self.assertEqual((meta.gyro_odr_raw, meta.gyro_count_raw,
                              meta.gyro_range_raw, meta.gyro_flags_raw),
                             (100, 1, 5, 0xc8))
            self.assertEqual(meta.gyro_bias_raw, (32767, -32768, 0x3412))
            self.assertEqual(decoded.accel_g, expected.accel_g)
            self.assertEqual(decoded.gyro_dps, expected.gyro_dps)
            # Unknown raw rate/range codes cannot rescale the existing view.
            raw[18] = 255
            raw[624] = 254
            changed = decode_v21(bytes(raw))
            self.assertEqual(changed.raw_metadata.accel_range_raw, 255)
            self.assertEqual(changed.raw_metadata.gyro_range_raw, 254)
            self.assertEqual(changed.accel_g, expected.accel_g)
            self.assertEqual(changed.gyro_dps, expected.gyro_dps)

    def test_v21_accel_rail_count_uses_declared_raw_vectors(self):
        for route in (0x2B, 0x2F):
            raw = bytearray(imu_inner(accel_count=2, gyro_count=1, packet_type=route))
            self.assertEqual(decode_v21(bytes(raw)).accel_rail_sample_count, 0)
            # Two clipped components in the same vector count once.
            struct.pack_into("<h", raw, 20, -32768)
            struct.pack_into("<h", raw, 220, 32767)
            struct.pack_into("<h", raw, 22, 32767)
            struct.pack_into("<h", raw, 24, -32768)  # stale third vector
            self.assertEqual(decode_v21(bytes(raw)).accel_rail_sample_count, 2)
            struct.pack_into("<H", raw, 16, 1)
            self.assertEqual(decode_v21(bytes(raw)).accel_rail_sample_count, 1)
            struct.pack_into("<H", raw, 16, 0)
            self.assertIsNone(decode_v21(bytes(raw)).accel_rail_sample_count)

    def test_revision18_with_v21_shape_is_not_motion(self):
        # Shape alone cannot establish a new record layout.
        other = bytearray(imu_inner())
        other[1] = 18
        self.assertEqual(decode_v21_with_reason(bytes(other)),
                         (None, "v21_wrong_revision_18"))

    def test_realtime_raw_type_is_accepted(self):
        buffer = decode_v21(imu_inner(packet_type=0x2B))
        self.assertIsNotNone(buffer)
        self.assertEqual(buffer.accel_count, 3)

    def test_implausible_counts_rejected(self):
        for accel, gyro in ((0, 0), (101, 3), (3, 101), (0xFFFF, 3)):
            with self.subTest(accel=accel, gyro=gyro):
                self.assertIsNone(decode_v21(imu_inner(accel, gyro)))

    def test_accel_only_or_gyro_only_block_decoded(self):
        accel_only = decode_v21(imu_inner(accel_count=3, gyro_count=0))
        self.assertIsNotNone(accel_only)
        self.assertEqual(accel_only.accel_count, 3)
        self.assertEqual(accel_only.gyro_count, 0)
        self.assertAlmostEqual(accel_only.duration_s, 0.03, places=6)

        gyro_only = decode_v21(imu_inner(accel_count=0, gyro_count=3))
        self.assertIsNotNone(gyro_only)
        self.assertEqual(gyro_only.accel_count, 0)
        self.assertEqual(gyro_only.gyro_count, 3)
        self.assertAlmostEqual(gyro_only.duration_s, 0.03, places=6)

    def test_real_whoop5043_sanitized_type43_imu_fixture(self):
        import base64
        import json
        import math
        from pathlib import Path
        from whoop.framing import GEN5_PROFILE, FrameReassembler

        fixture_path = Path(__file__).parent / "fixtures" / "whoop5_type43_imu_sanitized.json"
        data = json.loads(fixture_path.read_text(encoding="utf-8"))
        decoded_frames = []
        for entry in data["frames"]:
            raw_frame = base64.b64decode(entry["frame_base64"])
            reasm = FrameReassembler(GEN5_PROFILE)
            inners = reasm.feed(raw_frame)
            self.assertEqual(len(inners), 1)
            self.assertEqual(reasm.dropped_bytes, 0)
            self.assertEqual(reasm.bad_frames, 0)
            inner = inners[0]
            self.assertEqual(inner[13:20].hex(), entry["accel_prefix_hex"])
            self.assertEqual(inner[620:632].hex(), entry["gyro_prefix_hex"])
            rec = decode_v21(inner)
            self.assertIsNotNone(rec)
            self.assertEqual(rec.raw_metadata.accel_prefix.hex(), entry["accel_prefix_hex"])
            self.assertEqual(rec.raw_metadata.gyro_prefix.hex(), entry["gyro_prefix_hex"])
            self.assertEqual(rec.raw_metadata.accel_count_raw, entry["accel_count"])
            self.assertEqual(rec.raw_metadata.gyro_count_raw, entry["gyro_count"])
            self.assertEqual(rec.header.record_index, entry["record_index"])
            self.assertEqual(rec.header.unix, entry["unix"])
            self.assertEqual(rec.header.subsec_q15, entry["subsec_q15"])
            self.assertEqual(rec.accel_count, entry["accel_count"])
            self.assertEqual(rec.gyro_count, entry["gyro_count"])
            self.assertEqual(rec.accel_g[0][0], entry["first_accel_x_g"])
            if entry["first_gyro_x_dps"] is not None:
                self.assertEqual(rec.gyro_dps[0][0], entry["first_gyro_x_dps"])
            if entry["sample3_gyro_x_dps"] is not None:
                self.assertEqual(rec.gyro_dps[3][0], entry["sample3_gyro_x_dps"])
            for ax, ay, az in rec.accel_g:
                mag = math.sqrt(ax * ax + ay * ay + az * az)
                self.assertGreater(mag, 0.85)
                self.assertLess(mag, 1.25)
            decoded_frames.append(rec)

        self.assertEqual(len(decoded_frames), 3)
        self.assertEqual(sum(f.accel_count for f in decoded_frames), 299)
        self.assertEqual(sum(f.gyro_count for f in decoded_frames), 199)
        # Frame 2 contains the 3 Int16.min gyro warmup samples (-2000.0 dps)
        self.assertEqual(decoded_frames[1].gyro_dps[0], (-2000.0, -2000.0, -2000.0))

    def test_wrong_length_rejected(self):
        self.assertIsNone(decode_v21(imu_inner()[:1231]))
        self.assertIsNone(decode_v21(imu_inner() + b"\x00"))

    def test_unverified_packet_type_rejected(self):
        self.assertIsNone(decode_v21(imu_inner(packet_type=0x34)))
        rec, reason = decode_v21_with_reason(imu_inner(packet_type=0x33))
        self.assertIsNone(rec)
        self.assertEqual(reason, "v21_wrong_packet_type_0x33")

    def test_unknown_revision_same_shape_does_not_decode_as_v21(self):
        for route in (0x2F, 0x2B):
            for revision in (0, 20, 22, 24, 28, 255):
                with self.subTest(route=route, revision=revision):
                    inner = bytearray(imu_inner(packet_type=route))
                    inner[1] = revision
                    self.assertEqual(decode_v21_with_reason(bytes(inner)),
                                     (None, f"v21_wrong_revision_{revision}"))
            self.assertIsNotNone(decode_v21(imu_inner(packet_type=route)))

    def test_decode_v21_rejection_reasons_instrumented(self):
        self.assertEqual(decode_v21_with_reason(imu_inner()[:1231]), (None, "v21_bad_length_1231"))
        self.assertEqual(decode_v21_with_reason(imu_inner(0, 0)), (None, "v21_both_counts_zero"))
        self.assertEqual(decode_v21_with_reason(imu_inner(101, 1)), (None, "v21_accel_count_gt_100_101"))
        self.assertEqual(decode_v21_with_reason(imu_inner(1, 101)), (None, "v21_gyro_count_gt_100_101"))
        rec, reason = decode_v21_with_reason(imu_inner(100, 0))
        self.assertIsNotNone(rec)
        self.assertIsNone(reason)

    def test_v21_is_not_mixed_into_the_per_second_stream(self):
        self.assertIsNone(decode_record(imu_inner()))


class TestV20(unittest.TestCase):
    def test_decode_v20_valid_buffer(self):
        buf = bytearray(V20_INNER_LEN)
        buf[0] = 0x2F
        buf[1] = V20
        buf[2] = 0x80
        struct.pack_into("<I", buf, 3, 5001)
        struct.pack_into("<I", buf, 7, 1_800_000_123)
        struct.pack_into("<H", buf, 11, 8192)

        res = decode_v20(bytes(buf))
        self.assertIsNotNone(res)
        self.assertEqual(res.header.version, 20)
        self.assertEqual(res.header.record_index, 5001)
        self.assertEqual(res.unix, 1_800_000_123)
        self.assertEqual(len(res.raw_body), V20_INNER_LEN - 13)

        # Non-1Hz telemetry must not enter the per-second biometric stream
        self.assertIsNone(decode_record(bytes(buf)))

    def test_fifth_block_signed_adc_and_quality(self):
        buf = bytearray(V20_INNER_LEN)
        buf[:2] = b"\x2f\x14"
        struct.pack_into("<H", buf, 15, 25)
        start = 18 + 4 * 422
        struct.pack_into("<BBHBHBIh", buf, start, 3, 2, 200, 4, 0, 3, 32, -800)
        struct.pack_into("<3i", buf, start + 21, -524288, 524287, 524288)
        struct.pack_into("<3i", buf, start + 221, 7, 7, 7)
        buf[start - 1] = 0xA5
        buf[2127] = 0x5A

        record = decode_v20(bytes(buf))
        self.assertEqual(record.sample_rate_hz, 25)
        self.assertEqual(record.blocks[0].detector_a.samples, ())
        block = record.blocks[4]
        self.assertEqual((block.source_a, block.drive_a, block.flags), (2, 200, 0xA5))
        self.assertEqual(record.padding, 0x5A)
        self.assertEqual((block.detector_a.selector, block.detector_a.range, block.detector_a.offset),
                         (3, 32, -800))
        self.assertEqual(block.detector_a.samples, (-524288, 524287, None))
        self.assertEqual(block.detector_a.saturated_sample_count, 2)
        self.assertFalse(block.detector_a.is_flatline)
        self.assertTrue(block.detector_b.is_flatline)
        buf[start] = 51
        self.assertIsNone(decode_v20(bytes(buf)))

    def test_v20_leading_flags_metadata_and_all_waveform_offsets(self):
        buf = bytearray(V20_INNER_LEN)
        buf[:2] = b"\x2f\x14"
        buf[13:17] = bytes((4, 7, 25, 0))
        buf[2127] = 0xE9
        for index in range(5):
            start = 17 + index * 422
            buf[start] = 0xA0 + index
            struct.pack_into("<BBHBH", buf, start + 1, 50, 1,
                             0 if index == 3 else 100, 2, 0)
            buf[start + 8] = 3
            buf[start + 15] = 4
            struct.pack_into("<50i", buf, start + 22, *range(1000 * (index + 1), 1000 * (index + 1) + 50))
            struct.pack_into("<50i", buf, start + 222, *range(2000 * (index + 1), 2000 * (index + 1) + 50))
        record = decode_v20(bytes(buf))
        self.assertIsNotNone(record)
        self.assertEqual((record.afe_peripheral, record.collection_configuration, record.padding), (4, 7, 0xE9))
        self.assertEqual(record.raw_body, bytes(buf[13:]))
        self.assertEqual(record.sample_rate_hz, 25)
        for index, block in enumerate(record.blocks):
            self.assertEqual(block.flags, 0xA0 + index)
            self.assertEqual((block.detector_a.selector, block.detector_b.selector), (3, 4))
            self.assertEqual(block.detector_a.samples, tuple(range(1000 * (index + 1), 1000 * (index + 1) + 50)))
            self.assertEqual(block.detector_b.samples, tuple(range(2000 * (index + 1), 2000 * (index + 1) + 50)))
            self.assertEqual(block.is_dark_block, index == 3)
        quality = V20DrainQuality()
        quality.record(record)
        self.assertEqual(quality.dark_active_blocks, 1)
        self.assertEqual(quality.invalid_samples, 0)

    def test_decode_v20_rejection(self):
        buf = bytearray(V20_INNER_LEN)
        buf[0] = 0x2F
        buf[1] = V20
        self.assertIsNone(decode_v20(bytes(buf[:-1])))
        self.assertIsNone(decode_v20(bytes(buf) + b"\x00"))
        # Invalid revisions
        for rev in (0, 10, 18, 21, 22, 26, 255):
            buf[1] = rev
            self.assertIsNone(decode_v20(bytes(buf)))
        buf[1] = V20
        # Invalid packet types
        for pt in (0x00, 0x10, 0x24, 0x28, 0x2B, 0x30, 0x32, 0xFF):
            buf[0] = pt
            self.assertIsNone(decode_v20(bytes(buf)))

    def test_v20_drain_quality_aggregation(self):
        buf = bytearray(V20_INNER_LEN)
        buf[0] = 0x2F
        buf[1] = V20
        struct.pack_into("<H", buf, 15, 25)
        start = 18 + 4 * 422
        struct.pack_into("<BBHBHBIh", buf, start, 3, 2, 200, 4, 0, 3, 32, -800)
        struct.pack_into("<3i", buf, start + 21, -524288, 524287, 524288)
        struct.pack_into("<3i", buf, start + 221, 7, 7, 7)
        buf[start - 1] = 0xA5
        buf[2127] = 0x5A

        record = decode_v20(bytes(buf))
        self.assertIsNotNone(record)
        quality = V20DrainQuality()
        quality.record(record)
        self.assertEqual(quality.frames, 1)
        self.assertEqual(quality.invalid_samples, 1)
        self.assertEqual(quality.saturated_samples, 2)
        self.assertEqual(quality.flatline_slots, 1)

    def test_v20_zero_sample_rate_yields_none(self):
        buf = bytearray(V20_INNER_LEN)
        buf[0] = 0x2F
        buf[1] = V20
        struct.pack_into("<H", buf, 15, 0)
        rec = decode_v20(bytes(buf))
        self.assertIsNotNone(rec)
        self.assertIsNone(rec.sample_rate_hz)

    def test_v20_block_count_exceeding_capacity_rejected(self):
        for block_idx in range(5):
            buf = bytearray(V20_INNER_LEN)
            buf[0] = 0x2F
            buf[1] = V20
            start = 18 + block_idx * 422
            buf[start] = 51  # capacity guard is 50
            self.assertIsNone(decode_v20(bytes(buf)), f"Block {block_idx} with count 51 must be rejected")


class TestV22(unittest.TestCase):
    def test_tag5_reference_ring_copy_preserves_all_regions(self):
        buf = bytearray(V22_INNER_LEN)
        buf[0], buf[1], buf[13] = 47, 22, 5
        struct.pack_into("<IHHI24hIHBB", buf, 15, 0x12345678,
                         0xABCD, 0xBEEF, 0xFFFFFFFF, -32768, 32767,
                         *range(22), 0x01020304, 0xFEDC, 0xA5, 0xFE)
        buf[83:176] = bytes(range(93))
        record = decode_v22(bytes(buf))
        fields = record.tag5_wire_fields
        self.assertEqual(fields.embedded_word_raw, 0x12345678)
        self.assertEqual(fields.prefix_halfwords_raw, (0xABCD, 0xBEEF))
        self.assertEqual(fields.anchor_bits, 0xFFFFFFFF)
        self.assertEqual(fields.deltas_raw, (-32768, 32767, *range(22)))
        self.assertEqual(fields.suffix_word_raw, 0x01020304)
        self.assertEqual(fields.suffix_halfword_raw, 0xFEDC)
        self.assertEqual(fields.source_flag_raw, 0xA5)
        self.assertEqual(fields.source_processing_result_raw, 0xFE)
        self.assertEqual(fields.copied_ring_suffix_raw, bytes(buf[15:83]))
        self.assertEqual(fields.opaque_tail, bytes(range(93)))
        self.assertTrue(record.has_known_layout)
        self.assertIsNone(decode_record(bytes(buf)))
        for value in (0, 1, 2, 255):
            buf[82] = value
            self.assertEqual(decode_v22(bytes(buf)).tag5_wire_fields.source_processing_result_raw, value)
        buf[14] = 1
        self.assertIsNone(decode_v22(bytes(buf)).tag5_wire_fields)
        buf[14], buf[13] = 0, 4
        self.assertIsNone(decode_v22(bytes(buf)).tag5_wire_fields)

    def test_queued_wire_fields_preserve_all_body_regions(self):
        buf = bytearray(V22_INNER_LEN)
        buf[0], buf[1], buf[13] = 47, 22, 9
        struct.pack_into("<IHHIh", buf, 15, 0x12345678, 0xABCD, 0xBEEF, 0xFFFFFFFF, -32768)
        struct.pack_into("<IHBBB", buf, 125, 0x01020304, 0x0C0A, 1, 0xA5, 5)
        buf[134:176] = bytes(range(42))
        record = decode_v22(bytes(buf))
        wire = record.queued_wire_fields
        self.assertEqual((wire.prefix_word_raw, wire.prefix_halfword_raw,
                          wire.numeric_field_raw, wire.anchor_bits),
                         (0x12345678, 0xABCD, 0xBEEF, 0xFFFFFFFF))
        self.assertEqual(wire.deltas_raw, (-32768,) + (0,) * 48)
        self.assertEqual((wire.suffix_word_raw, wire.packed_metadata_raw,
                          wire.flag_raw, wire.reserved_byte_raw, wire.channel_raw),
                         (0x01020304, 0x0C0A, 1, 0xA5, 5))
        self.assertEqual(wire.opaque_tail, bytes(range(42)))
        self.assertEqual(record.queued_optical.metadata_bit3_raw, 1)
        buf[14] = 1
        self.assertIsNone(decode_v22(bytes(buf)).queued_wire_fields)

    def test_version9_packed_metadata_preserves_raw_and_ambiguous_availability(self):
        buf = bytearray(V22_INNER_LEN)
        buf[0], buf[1], buf[13], buf[133] = 0x2F, V22, 9, 5
        struct.pack_into("<H", buf, 129, 0xABE6)
        q = decode_v22(bytes(buf)).queued_optical
        self.assertIsNotNone(q)
        self.assertEqual(q.packed_metadata, 0xABE6)
        self.assertEqual((q.metadata_group_raw, q.metadata_bit2_raw,
            q.metadata_bits4_to5_raw, q.metadata_bits6_to7_raw,
            q.metadata_bits8_to11_raw, q.metadata_upper_nibble_raw), (2, 1, 2, 3, 11, 10))
        struct.pack_into("<H", buf, 129, 0x0C02)
        self.assertIsNotNone(decode_v22(bytes(buf)).queued_optical)
        buf[14] = 1
        self.assertIsNone(decode_v22(bytes(buf)).queued_optical)

    def test_decode_v22_valid_telemetry(self):
        buf = bytearray(V22_INNER_LEN)
        buf[0] = 0x2F
        buf[1] = V22
        buf[2] = 0x80
        struct.pack_into("<I", buf, 3, 777)
        struct.pack_into("<I", buf, 7, 1_800_000_456)
        struct.pack_into("<H", buf, 11, 4096)
        buf[13] = 4  # Tag 4

        res = decode_v22(bytes(buf))
        self.assertIsNotNone(res)
        self.assertEqual(res.header.version, 22)
        self.assertEqual(res.header.record_index, 777)
        self.assertEqual(res.unix, 1_800_000_456)
        self.assertEqual(res.tag, 4)
        self.assertTrue(res.has_known_layout)
        self.assertEqual(len(res.raw_body), V22_INNER_LEN - 13)

        # Non-1Hz telemetry must not enter the per-second biometric stream
        self.assertIsNone(decode_record(bytes(buf)))

    def test_decode_v22_rejection(self):
        buf = bytearray(V22_INNER_LEN)
        buf[0] = 0x2F
        buf[1] = V22
        self.assertIsNone(decode_v22(bytes(buf[:-1])))
        self.assertIsNone(decode_v22(bytes(buf) + b"\x00"))
        buf[1] = 18
        self.assertIsNone(decode_v22(bytes(buf)))
        buf[1] = V22
        buf[0] = 0x28
        self.assertIsNone(decode_v22(bytes(buf)))


class TestType5152(unittest.TestCase):
    """Tests for Type 51/52 IMU streaming frame decoder.

    WARNING: These tests use synthetic frames. The Type 51/52 format has NOT been
    verified against real WHOOP 5/MG hardware captures. The decoder should be
    considered experimental until validated with actual device data.
    """

    ACCEL_X_OFFSET = 20
    ACCEL_Y_OFFSET = 220
    ACCEL_Z_OFFSET = 420
    GYRO_X_OFFSET = 632
    GYRO_Y_OFFSET = 832
    GYRO_Z_OFFSET = 1032
    ACCEL_COUNT_OFFSET = 16
    GYRO_COUNT_OFFSET = 622

    def _make_frame(
        self,
        inner_type: int = 0x2B,
        revision: int = 51,
        accel_count: int = 2,
        gyro_count: int = 2,
    ) -> bytes:
        """Build a CRC-valid synthetic experimental revision frame."""
        from whoop.framing import build_frame

        inner_len = 1232
        frame = bytearray(inner_len)
        inner = 0

        def put_u16(value: int, offset: int) -> None:
            if offset + 1 >= inner_len:
                return
            frame[inner + offset] = value & 0xFF
            frame[inner + offset + 1] = (value >> 8) & 0xFF

        def put_i16(value: int, offset: int) -> None:
            put_u16(value & 0xFFFF, offset)

        frame[inner + 0] = inner_type
        frame[inner + 1] = revision
        frame[inner + 2] = 0x00
        record_index = 5001
        for i in range(4):
            frame[inner + 3 + i] = (record_index >> (8 * i)) & 0xFF
        epoch = 1_700_000_000
        for i in range(4):
            frame[inner + 7 + i] = (epoch >> (8 * i)) & 0xFF
        put_u16(16384, 11)  # sub-second Q15
        put_u16(accel_count, self.ACCEL_COUNT_OFFSET)
        put_u16(gyro_count, self.GYRO_COUNT_OFFSET)

        for i in range(max(accel_count, gyro_count)):
            put_i16(4096 + i, self.ACCEL_X_OFFSET + 2 * i)
            put_i16(-2048 + i, self.ACCEL_Y_OFFSET + 2 * i)
            put_i16(8192 + i, self.ACCEL_Z_OFFSET + 2 * i)
            put_i16(16384 + i, self.GYRO_X_OFFSET + 2 * i)
            put_i16(-8192 + i, self.GYRO_Y_OFFSET + 2 * i)
            put_i16(32767 - i, self.GYRO_Z_OFFSET + 2 * i)

        return build_frame(bytes(frame))

    def test_decodes_type51_realtime(self):
        from whoop.type51_52 import decode_type51_frame

        frame = self._make_frame(inner_type=0x2B, revision=51, accel_count=2, gyro_count=2)
        result = decode_type51_frame(frame)
        self.assertIsNotNone(result)
        self.assertEqual(result.revision, 51)
        self.assertEqual(result.header_type, 0x2B)
        self.assertEqual(result.accel_count, 2)
        self.assertEqual(result.gyro_count, 2)
        self.assertEqual(len(result.samples), 2)
        self.assertAlmostEqual(result.samples[0].accel_g[0], 1.0, places=4)
        self.assertAlmostEqual(result.samples[0].gyro_dps[0], 1000.0, places=2)

    def test_decodes_type52_historical(self):
        from whoop.type51_52 import decode_type52_frame

        frame = self._make_frame(inner_type=0x2F, revision=52, accel_count=2, gyro_count=2)
        result = decode_type52_frame(frame)
        self.assertIsNotNone(result)
        self.assertEqual(result.revision, 52)
        self.assertEqual(result.header_type, 0x2F)

    def test_type51_rejects_wrong_inner_type(self):
        from whoop.type51_52 import decode_type51_frame

        frame = self._make_frame(inner_type=0x2F, revision=51)
        self.assertIsNone(decode_type51_frame(frame))

    def test_type52_rejects_wrong_revision(self):
        from whoop.type51_52 import decode_type52_frame

        frame = self._make_frame(inner_type=0x2F, revision=51)
        self.assertIsNone(decode_type52_frame(frame))

    def test_rejects_invalid_counts(self):
        from whoop.type51_52 import decode_type51_frame

        for accel, gyro in ((0, 3), (3, 0), (101, 3), (3, 101)):
            with self.subTest(accel=accel, gyro=gyro):
                frame = self._make_frame(accel_count=accel, gyro_count=gyro)
                self.assertIsNone(decode_type51_frame(frame))

    def test_rejects_invalid_packet_type(self):
        from whoop.type51_52 import decode_type51_frame

        self.assertIsNone(decode_type51_frame(b"\x00" * 100))

    def test_rejects_truncated_frame(self):
        from whoop.type51_52 import decode_type51_frame

        self.assertIsNone(decode_type51_frame(self._make_frame()[:50]))

    def test_pairs_only_common_count(self):
        from whoop.type51_52 import decode_type51_frame

        result = decode_type51_frame(self._make_frame(accel_count=1, gyro_count=3))
        self.assertIsNotNone(result)
        self.assertEqual(len(result.samples), 1)

        result = decode_type51_frame(self._make_frame(accel_count=3, gyro_count=1))
        self.assertIsNotNone(result)
        self.assertEqual(len(result.samples), 1)

    def test_crc_valid_frame_with_truncated_count_or_declared_axis_returns_none(self):
        from whoop.framing import build_frame, parse_frame
        from whoop.type51_52 import decode_type51_frame, decode_type52_frame

        pairs = ((0x2B, 51, decode_type51_frame), (0x2F, 52, decode_type52_frame))
        for inner_type, revision, decode in pairs:
            inner = self._make_frame(inner_type, revision, accel_count=1, gyro_count=3)[8:-4]
            for size in (32, 624, 1032, 1036):
                with self.subTest(revision=revision, size=size):
                    frame = build_frame(inner[:size])
                    self.assertIsNotNone(parse_frame(frame))
                    self.assertIsNone(decode(frame))

    def test_experimental_decoder_rejects_crc_failures_without_changing_good_result(self):
        from whoop.framing import build_frame
        from whoop.type51_52 import decode_type51_frame

        frame = build_frame(self._make_frame()[8:-4])
        good = decode_type51_frame(frame)
        self.assertIsNotNone(good)
        for pos in (6, 28, len(frame) - 1):
            with self.subTest(pos=pos):
                bad = bytearray(frame)
                bad[pos] ^= 1
                self.assertIsNone(decode_type51_frame(bytes(bad)))

    def test_rejects_v21_frame_format(self):
        """Type 51/52 decoder must reject V21 1232-byte frames."""
        from whoop.type51_52 import decode_type51_52, PacketTypeRealtimeRaw
        from whoop.records import decode_v21

        v21_frame = bytearray(1232)
        v21_frame[0] = 0x2B
        v21_frame[1] = 21
        v21_frame[16] = 100
        v21_frame[622] = 100

        self.assertIsNone(decode_type51_52(bytes(v21_frame)),
                          "Type 51/52 decoder must reject V21 fixed-length frame")
        v21_result = decode_v21(bytes(v21_frame))
        self.assertIsNotNone(v21_result, "V21 decoder should accept this frame")

    def test_dedicated_packets_and_experimental_revisions_stay_separate(self):
        from whoop import decode_experimental_revision_51_52_frame, decode_type51_52
        from whoop.framing import build_frame
        from whoop.raw_pipeline_diagnostics import decode_dedicated_imu_frame

        for packet_type in (0x33, 0x34):
            with self.subTest(packet=packet_type):
                inner = bytearray(32)
                inner[0] = packet_type
                struct.pack_into("<HH6H", inner, 16, 1, 1, 32768, 1, 65535, 101, 102, 103)
                frame = build_frame(bytes(inner))
                raw = decode_dedicated_imu_frame(frame)
                self.assertIsNotNone(raw)
                self.assertEqual(raw.accelerometer, [[32768], [1], [65535]])
                self.assertIsNone(decode_experimental_revision_51_52_frame(frame))
                self.assertIsNone(decode_type51_52(frame))

        revision_frame = self._make_frame()
        experimental = decode_experimental_revision_51_52_frame(revision_frame)
        self.assertIsNotNone(experimental)
        self.assertEqual(experimental, decode_type51_52(revision_frame))
        self.assertIsNone(decode_dedicated_imu_frame(revision_frame))

    def test_treats_type43_and_type47_as_v21(self):
        """Inner[0]=0x2B/0x2F with revision!=51/52 should go to V21 decoder."""
        from whoop.type51_52 import decode_type51_52

        frame_43 = self._make_frame(inner_type=0x2B, revision=43)
        frame_47 = self._make_frame(inner_type=0x2F, revision=47)

        self.assertIsNone(decode_type51_52(frame_43),
                          "Type 51/52 rejects revision 43 (Type 43)")
        self.assertIsNone(decode_type51_52(frame_47),
                          "Type 51/52 rejects revision 47 (Type 47)")


if __name__ == "__main__":
    unittest.main()
