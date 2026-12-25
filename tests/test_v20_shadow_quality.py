"""Matched synthetic decoder and quality controls for the passive R20 audit."""
from __future__ import annotations

import io
import json
import struct
import unittest

from tools.r20_optical_shadow_replay import summarize_r20_shadow
from whoop.crc import crc16_modbus
from whoop.framing import build_frame
from whoop.records import decode_live_v20, decode_v20, V20DrainQuality
from whoop.v20_shadow_quality import assess_v20_shadow, V20TailProvenance as Tail


def fixture(route, variant="duplicate", tail=0):
    """Identical integer fixture generator in V20ShadowQualityTests.swift."""
    b = bytearray(2128)
    b[:2] = bytes((route, 20))
    b[13:17] = bytes((4, 0, 25, 0))
    for index in (0, 4):
        start = 17 + index * 422
        drive = 0 if variant == "all_dark" else (200 if variant == "distinct" and index == 4 else 100)
        struct.pack_into("<BBHBH", b, start + 1, 25, 1, drive, 2, 0)
        for offset in (start + 8, start + 15):
            struct.pack_into("<BIh", b, offset, 3, 32, 0)
        values = [10000 + (j % 20) * 50 for j in range(25)]
        if index == 4:
            if variant == "rail":
                values[3] = 524287
            elif variant == "bad_container":
                values[3] = 524288
            elif variant == "flatline":
                values = [10000] * 25
        for offset in (start + 22, start + 222):
            struct.pack_into("<25i", b, offset, *values)
    b[2127] = tail
    return bytes(b)


# Each tuple: variant, tail, old structural eligible, shadow eligible,
# clean blocks, clean slots, exact observational signatures.
CASES = (
    ("duplicate", 0, True, True, 2, 4, 1),
    ("duplicate", 1, True, False, 2, 4, 1),
    ("duplicate", 255, True, False, 2, 4, 1),
    ("distinct", 0, True, True, 2, 4, 2),
    ("rail", 0, False, False, 1, 2, 1),
    ("bad_container", 0, True, True, 1, 2, 1),
    ("flatline", 0, False, False, 1, 2, 1),
    ("all_dark", 0, False, False, 0, 0, 0),
)

DATA = "fd4b0005-cce1-4033-93ce-002d5875f58a"
EVENT = "fd4b0004-cce1-4033-93ce-002d5875f58a"


def inbound(inner):
    frame = bytearray(build_frame(inner))
    frame[4:6] = b"\x01\x00"
    frame[6:8] = crc16_modbus(frame[:6]).to_bytes(2, "little")
    return bytes(frame)


class V20ShadowQualityTests(unittest.TestCase):
    def test_matched_live_and_historical_decoder_controls(self):
        for route, decoder, other in ((0x2B, decode_live_v20, decode_v20),
                                      (0x2F, decode_v20, decode_live_v20)):
            for variant, tail, old, new, blocks, slots, signatures in CASES:
                with self.subTest(route=route, variant=variant, tail=tail):
                    inner = fixture(route, variant, tail)
                    record = decoder(inner)
                    self.assertIsNotNone(record)
                    self.assertIsNone(other(inner))
                    before = V20DrainQuality()
                    before.record(record)
                    report = assess_v20_shadow(record)
                    self.assertEqual(record.padding, tail)
                    self.assertEqual(record.raw_body, inner[13:])
                    self.assertEqual(report.tail_provenance,
                                     Tail.OBSERVED_ZERO_TAIL if tail == 0 else Tail.UNVERIFIED_NONZERO_TAIL)
                    self.assertEqual((report.structurally_clean_25hz,
                                      report.observed_tail_compatible_clean_25hz,
                                      report.clean_driven_blocks,
                                      report.clean_driven_slots,
                                      report.unique_clean_observational_signatures),
                                     (old, new, blocks, slots, signatures))
                    after = V20DrainQuality()
                    after.record(record)
                    self.assertEqual(before, after)

    def test_sequence_and_frame_tail_are_not_independent_observations(self):
        a = bytearray(fixture(0x2F))
        first = decode_v20(bytes(a))
        a[3:7] = b"\xff\xff\xff\xff"
        a[2127] = 255
        changed = decode_v20(bytes(a))
        self.assertEqual(assess_v20_shadow(first).unique_clean_observational_signatures, 1)
        self.assertEqual(assess_v20_shadow(changed).unique_clean_observational_signatures, 1)

    def test_inactive_emitter_selector_does_not_create_signature(self):
        raw = bytearray(fixture(0x2F))
        raw[17 + 4 * 422 + 5] = 42  # source B; drive B remains zero
        self.assertEqual(assess_v20_shadow(decode_v20(bytes(raw))).unique_clean_observational_signatures, 1)

    def test_non25hz_and_decoder_rejection_remain_unqualified(self):
        raw = bytearray(fixture(0x2F))
        raw[15:17] = (50).to_bytes(2, "little")
        shadow = assess_v20_shadow(decode_v20(bytes(raw)))
        self.assertFalse(shadow.structurally_clean_25hz)
        self.assertFalse(shadow.observed_tail_compatible_clean_25hz)
        self.assertEqual(shadow.clean_driven_slots, 0)
        self.assertEqual(shadow.unique_clean_observational_signatures, 0)
        raw[18] = 51
        self.assertIsNone(decode_v20(bytes(raw)))
        self.assertIsNone(decode_v20(fixture(0x2F)[:-1]))

    def test_replay_wire_and_route_filtering(self):
        def chunk(data, route=DATA):
            return {"uuid": route, "chunk": data.hex()}

        live = inbound(fixture(0x2B))
        bad = bytearray(inbound(fixture(0x2F)))
        bad[-1] ^= 1
        rows = [
            chunk(live[:11]), chunk(live[11:]),
            {"frame": {"uuid": DATA, "inner": fixture(0x2B).hex()}},
            chunk(inbound(fixture(0x2F, tail=1))),
            chunk(inbound(fixture(0x2F)), EVENT),
            chunk(bytes(bad)),
        ]
        report = summarize_r20_shadow(
            io.BytesIO(("\n".join(map(json.dumps, rows)) + "\n").encode()), ".jsonl")
        live_counts = report["r20_occurrences_by_route"]["live"]
        history_counts = report["r20_occurrences_by_route"]["history"]
        self.assertEqual(live_counts["received_frames"], 1)
        self.assertEqual(live_counts["observed_tail_compatible_clean_25hz_frames"], 1)
        self.assertEqual(history_counts["received_frames"], 1)
        self.assertEqual(history_counts["structurally_clean_25hz_frames"], 1)
        self.assertEqual(history_counts["observed_tail_compatible_clean_25hz_frames"], 0)
        self.assertEqual(history_counts["unverified_nonzero_tail"], 1)
        self.assertGreaterEqual(report["capture_counters"]["bad_wire_frames"], 1)
        self.assertEqual(report["capture_counters"]["explicit_frame_rows_ignored"], 1)
        self.assertFalse(report["independent_optical_paths_validated"])
        self.assertFalse(report["production_metric_validated"])
