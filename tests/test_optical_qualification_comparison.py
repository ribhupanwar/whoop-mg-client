"""Aggregate report regression; synthetic records, not physical calibration."""
import struct
import unittest
from types import SimpleNamespace

from whoop.records import decode_v26
from whoop.research_optical_coverage import V26WireCoverage, V22LayoutCoverage
from whoop.research_firmware_r22 import compare_writer_body, inspect_writer_layout, PINNED_IMAGE_SHA256


def make_v26(morphology=1, *, anchor=100, delta=1, flags=0x80):
    frame = bytearray(76)
    frame[:3] = bytes((47, 26, flags))
    struct.pack_into("<IIH", frame, 3, 1, 1769000000, 0)
    struct.pack_into("<i24h", frame, 15, anchor, *([delta] * 24))
    frame[74] = morphology
    return bytes(frame)


def make_r22_body(tag, code, *, first_rail=False, subversion=0):
    body = bytearray(163)
    body[:2] = bytes((tag, subversion))
    if tag == 3:
        struct.pack_into("<H", body, 52, 0x8000)
        struct.pack_into("<H", body, 104, 0x7FFF)
    if first_rail:
        struct.pack_into("<h", body, 6, -32768)
    struct.pack_into("<I", body, 106 if tag == 3 else 104, code << 29)
    return bytes(body)


class OpticalQualificationComparisonTests(unittest.TestCase):
    def test_morphology_only_exclusion_counts_are_separate(self):
        coverage = V26WireCoverage()
        for code, count in ((0, 65), (1, 14)):
            for _ in range(count):
                inner = make_v26(code)
                coverage.record(inner, decode_v26(inner))
        result = coverage.summary()["qualification_comparison"]
        self.assertEqual(result["legacy_structural_gate_frames"], 79)
        self.assertEqual(result["previous_combined_gate_frames"], 14)
        self.assertEqual(result["structural_qualified_frames"], 79)
        self.assertEqual(result["morphology_eligible_frames"], 14)
        self.assertEqual(result["morphology_only_excluded_frames"], 65)
        self.assertEqual(result["structural_by_raw_morphology"], {0: 65, 1: 14})

    def test_real_structural_failures_and_unknown_morphology(self):
        coverage = V26WireCoverage()
        for inner in (make_v26(2), make_v26(1, anchor=-524288),
                      make_v26(1, delta=0), make_v26(1, delta=32767),
                      make_v26(1, anchor=524280), make_v26(1, flags=0)):
            coverage.record(inner, decode_v26(inner))
        result = coverage.summary()["qualification_comparison"]
        self.assertEqual(result["structural_qualified_frames"], 1)
        self.assertEqual(result["morphology_eligible_frames"], 0)
        self.assertEqual(result["morphology_only_excluded_frames"], 1)
        self.assertEqual(result["structural_by_raw_morphology"], {2: 1})
        for reason in ("adc_rail", "flatline", "ambiguous_delta", "out_of_range", "non_25_hz"):
            self.assertGreater(result["structural_rejections_nonexclusive"][reason], 0)

    def test_r22_reference_prefix_and_raw_status_census(self):
        coverage = V22LayoutCoverage()
        for tag, code, rail, subversion in ((1, 3, True, 0), (3, 2, False, 0),
                                            (3, 1, True, 0), (3, 0, False, 1)):
            body = make_r22_body(tag, code, first_rail=rail, subversion=subversion)
            record = SimpleNamespace(raw_body=body, tag=tag, tag6_wire_fields=None,
                                     tag3_firmware_layout=None, tagged_fields=None, queued_optical=None)
            coverage.record(record)
        result = coverage.summary()["reference_writer_optical_coverage"]
        self.assertFalse(result["capture_firmware_equivalence_verified"])
        self.assertEqual(result["by_tag"][1], {
            "observations": 1, "written_positions": 50, "unambiguous_prefix_positions": 1,
            "ambiguous_windows": 1, "status_code_counts": {3: 1},
        })
        self.assertEqual(result["by_tag"][3], {
            "observations": 2, "written_positions": 96, "unambiguous_prefix_positions": 73,
            "ambiguous_windows": 1, "status_code_counts": {1: 1, 2: 1},
        })

    def test_reference_body_comparison_preserves_digest_gate(self):
        body = make_r22_body(3, 2)
        inner = b"\x2f\x16" + b"\x00" * 11 + body
        self.assertIsNone(inspect_writer_layout(inner, reference_image_sha256="wrong"))
        self.assertEqual(inspect_writer_layout(inner, reference_image_sha256=PINNED_IMAGE_SHA256),
                         compare_writer_body(body))
        self.assertIsNone(compare_writer_body(body[:-1]))
        self.assertIsNone(compare_writer_body(make_r22_body(3, 0, subversion=1)))


if __name__ == "__main__":
    unittest.main()
