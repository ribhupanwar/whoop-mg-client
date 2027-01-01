"""Author synthetic frames; assertions preserve live decoder and diagnostic contracts."""
from dataclasses import asdict
import struct
import unittest

from tools.research.r21_range_report import report
from tools.research.verify_android_54830_imu_contract import paired_r21
from whoop.accuracy.r21_range_evidence import inspect_r21_range_evidence
from whoop.firmware_telemetry import OpticalAndSpectralQualitySummary, analyze_window
from whoop.records import decode_v18, decode_v21


def r21(ar=3, gr=5, na=2, ng=2, ao=100, go=100, q15=8192, value=8192, gyro_flags=2):
    b = bytearray(1232)
    b[:3] = bytes((0x2B, 21, 0x80))
    struct.pack_into("<IIH", b, 3, 42, 1797900000, q15)
    b[13] = 4
    struct.pack_into("<HHBB", b, 14, ao, na, ar, 0)
    struct.pack_into("<HHBB", b, 620, go, ng, gr, gyro_flags)
    for pos in (20, 220, 420, 632, 832, 1032):
        struct.pack_into("<100h", b, pos, *([value] * 100))
    return bytes(b)


def r18(unix, code):
    b = bytearray(112)
    b[:2] = bytes((0x2F, 18))
    struct.pack_into("<II", b, 3, unix, unix)
    b[14] = 82
    b[97] = code
    return decode_v18(bytes(b))


class MotionReferenceAdoptionTests(unittest.TestCase):
    def test_all_twenty_android_range_pairs_with_nominal_legacy_unchanged(self):
        for ar in range(1, 5):
            for gr in range(1, 6):
                with self.subTest(ar=ar, gr=gr):
                    raw = r21(ar=ar, gr=gr)
                    _, ax, gx = paired_r21(raw)
                    v = inspect_r21_range_evidence(raw)
                    self.assertEqual(v.accel.reference_values, ax)
                    self.assertEqual(v.gyro.reference_values, gx)
                    self.assertEqual(v.accel.nominal_range_code, ar == 3)
                    self.assertEqual(v.gyro.nominal_range_code, gr == 5)
                    self.assertEqual(decode_v21(raw).accel_g[0], (2., 2., 2.))
                    self.assertEqual(decode_v21(raw).gyro_dps[0], (500., 500., 500.))

    def test_unknown_range_does_not_erase_other_channel(self):
        raw = r21(ar=0, gr=4)
        v = inspect_r21_range_evidence(raw)
        self.assertEqual(v.accel.raw_vectors[0], (8192,)*3)
        self.assertIsNone(v.accel.reference_values)
        self.assertEqual(v.accel.issues, ("unknown_range",))
        self.assertEqual(v.gyro.reference_values[0], (250.,)*3)

    def test_absent_and_measured_zero_not_equal_for_either_flag(self):
        for flags in (2, 6):
            absent = inspect_r21_range_evidence(r21(ng=0, value=0, gyro_flags=flags))
            zero = inspect_r21_range_evidence(r21(value=0, gyro_flags=flags))
            self.assertEqual(absent.gyro.flags, zero.gyro.flags)
            self.assertEqual(absent.gyro.issues, ("absent",))
            self.assertIsNone(absent.gyro.reference_values)
            self.assertIsNone(absent.gyro.rail_vectors)
            self.assertEqual(zero.gyro.reference_values, ((0., 0., 0.),)*2)
            self.assertEqual(zero.gyro.rail_vectors, 0)

    def test_independent_unequal_counts_do_not_pad_or_truncate(self):
        v = inspect_r21_range_evidence(r21(na=1, ng=3))
        self.assertEqual(len(v.accel.reference_values), 1)
        self.assertEqual(len(v.gyro.reference_values), 3)

    def test_rail_unknown_clock_and_rate_remain_unqualified(self):
        v = inspect_r21_range_evidence(r21(ao=99, q15=32768, value=-32768))
        self.assertEqual(v.accel.issues, ("non_nominal_rate", "invalid_q15", "signed_rail"))
        self.assertEqual(v.gyro.rail_vectors, 2)
        self.assertIsNone(v.gyro.reference_values)
        self.assertIsNone(v.accel.reference_values)
        self.assertIsNone(inspect_r21_range_evidence(r21(na=101)))

    def test_report_only_counts_data_route_and_keeps_wire_profiles(self):
        raw = r21(ar=4, ng=0, gyro_flags=6)
        value = report([("fd4b0004_evt", raw), ("fd4b0005_data", raw)])
        self.assertEqual(value["records"], {
            "live/accel_alternate_reference_available": 1,
            "live/accel_reference_available": 1,
            "live/seen": 1,
        })
        self.assertEqual(value["issues"], {"live/gyro/absent": 1})
        self.assertNotIn("8192", str(value))

    def test_spectral_ceiling_is_separate_and_legacy_median_unchanged(self):
        a = analyze_window([r18(10, 0), r18(11, 42), r18(12, 255), r18(12, 255)]).optical
        self.assertEqual(a.nonzero_spectral_peak_seconds, 2)
        self.assertEqual(a.spectral_at_ceiling_seconds, 1)
        self.assertEqual(a.saturated_seconds, 0)
        self.assertEqual(a.median_spectral_peak_cpm, (42+255)/2*375/512)
        self.assertEqual(a.median_interior_spectral_coordinate_cpm, 42*375/512)

    def test_all_ceiling_and_legacy_summary_have_distinct_meaning(self):
        new = analyze_window([r18(10, 255)]).optical
        self.assertEqual(new.spectral_at_ceiling_seconds, 1)
        self.assertIsNone(new.median_interior_spectral_coordinate_cpm)
        self.assertEqual(OpticalAndSpectralQualitySummary(**asdict(new)), new)
        d = asdict(new)
        del d["spectral_at_ceiling_seconds"]
        del d["median_interior_spectral_coordinate_cpm"]
        self.assertIsNone(OpticalAndSpectralQualitySummary(**d).spectral_at_ceiling_seconds)
        self.assertEqual(analyze_window([r18(10, 0)]).optical.spectral_at_ceiling_seconds, 0)


if __name__ == "__main__":
    unittest.main()
