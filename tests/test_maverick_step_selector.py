"""Synthetic firmware geometry and Gen5 wire fixtures only."""
from collections import Counter
import io
import json
import struct
import unittest
import zipfile

from tools.research import replay_v18_step_sources as replay
from tools.research import verify_maverick_step_selector as trace
from tools.research.verify_maverick_gait import FLASH_BIAS
from tools.v18_relationship_audit import read_member
from whoop import compact_capture as cap
from whoop.framing import build_frame


def record(t, count, alt=0, marker=16, code=1, period=100, index=None):
    buf = bytearray(112)
    buf[:2] = b"\x2f\x12"
    struct.pack_into("<II", buf, 3, t if index is None else index, t)
    struct.pack_into("<HHHBB", buf, 49, count, period, alt, code, marker)
    return bytes(buf)


def capture(*frames):
    return cap.MAGIC + b"".join(cap.encode_record(cap.CHUNK, "fd4b0005", 1, f) for f in frames)


def archive(*members):
    raw = io.BytesIO()
    with zipfile.ZipFile(raw, "w") as z:
        for i, member in enumerate(members):
            z.writestr(f"private-{i}.strapcap", member)
    raw.seek(0)
    return raw


class SelectorTests(unittest.TestCase):
    def test_mismatched_image(self):
        with self.assertRaises(ValueError):
            trace.audit(bytes(1024))

    def test_layer_chain_and_incompatible_widths(self):
        buf = bytearray(0x73A00)
        struct.pack_into("<H", buf, 0x7395C, 0x4A11)
        struct.pack_into("<I", buf, 0x73968, 0x1220F04F)
        struct.pack_into("<I", buf, 0x73978, 0xC044F8DF)
        struct.pack_into("<HH", buf, 0x739A4, 51, 32)
        struct.pack_into("<HH", buf, 0x739C0, 32, 1)
        self.assertEqual(trace.dimensions(buf), [51, 32, 32, 1])
        for pc in (0x739A4, 0x7396A, 0x739C2, 0x7397B, 0x7395D):
            bad = buf.copy()
            bad[pc] ^= 1
            with self.assertRaises(ValueError):
                trace.dimensions(bad)

    def test_flag_slot_and_fallback(self):
        buf = bytearray(0x80000)
        for at, word in [(0x6879E, 0x2016), (0x7AAB6, 0x2228), (0x7AAB4, 0x4B04),
                         (0x68674, 0x2500), (0x584FC, 0x4800), (0x5B2D2, 0x4801),
                         (0x58A8C, 0x4F00)]:
            struct.pack_into("<H", buf, at, word)
        struct.pack_into("<I", buf, 0x7AAC8, FLASH_BIAS)
        buf[880:894] = b"enable_rocky2\0"
        buf[0x68618 + 21] = 46
        for at in (0x58500, 0x5B2D8, 0x58A90):
            struct.pack_into("<I", buf, at, 4096)
        struct.pack_into("<HH", buf, 0x58A9A, 0xF897, 0x600F)
        self.assertIsNone(trace.configuration(buf)["device_value"])
        for at in (880, 0x68618 + 21, 0x58A9C, 0x6879E):
            bad = buf.copy()
            bad[at] ^= 1
            with self.assertRaises(ValueError):
                trace.configuration(bad)

    def test_instruction_width_base_and_register(self):
        data = struct.pack("<HH", 0xF8A4, 0x1039)
        self.assertEqual(trace.memory(data, 0, "strh", 4, 1), 57)
        for args in [("strb", 4, 1), ("ldrh", 4, 1), ("strh", 4, 0), ("strh", 5, 1)]:
            with self.assertRaises(ValueError):
                trace.memory(data, 0, *args)

    def test_direct_call_and_tail_only(self):
        d = struct.pack("<6H", 0xF000, 0xF802, 0xF7FF, 0xBFFE, 0xF000, 0x8000)
        self.assertEqual(trace.direct_sites(d, [4, 8, 12]), {4: [4], 8: [0], 12: []})


class ReplayTests(unittest.TestCase):
    @staticmethod
    def start(minor):
        data = bytearray(40)
        data[0], data[2] = 49, 1
        struct.pack_into("<IIII", data, 21, 50, minor, 1, 0)
        return bytes(data)

    def test_completed_transfers_never_bridge_counter_pairs(self):
        end = bytes([49, 0, 2]) + bytes(21)
        frames = [record(0, 1), self.start(44), record(1, 2), end, self.start(44),
                  record(2, 3), end, self.start(43), record(3, 4)]
        out = replay.audit(archive(capture(*map(build_frame, frames))))
        self.assertEqual(out["occurrences"]["software_primary_pairs"], 3)
        self.assertEqual(out["records_outside_closed_transfers"], 2)
        by_firmware = out["by_closed_transfer_firmware"]
        self.assertEqual(list(by_firmware), ["50.44.1.0"])
        self.assertEqual(by_firmware["50.44.1.0"]["records"], 2)
        self.assertEqual(by_firmware["50.44.1.0"]["closed_transfers"], 2)
        self.assertNotIn("software_primary_pairs", by_firmware["50.44.1.0"])

    def test_broken_or_other_route_end_cannot_close_transfer(self):
        end = bytes([49, 0, 2]) + bytes(21)
        member = replay.Member()
        member.observe("a", self.start(43))
        member.observe("a", record(1, 7))
        member.observe("b", end)
        member.observe("a", end[:-1])
        member.observe("a", end)
        self.assertFalse(member.completed)
        member.observe("a", self.start(44))
        member.observe("a", self.start(43))
        member.observe("b", record(3, 1))
        member.observe("a", record(4, 2))
        member.observe("a", end)
        self.assertEqual(member.completed["50.43.1.0"]["records"], 1)
        self.assertNotIn("50.44.1.0", member.completed)

    def test_route_isolation_and_different_deltas(self):
        c = replay.Comparison()
        for i, (p, a) in enumerate([(7, 0), (9, 0), (9, 2), (21, 3), (23, 5)]):
            c.observe("a", record(i, p, a, code=2))
            c.observe("b", record(i, 70, marker=0, code=0))
        for k in ("same_delta", "hardware_only_increased", "software_only_increased",
                  "both_increased_unequally", "software_primary_above_six"):
            self.assertEqual(c.counts[k], 1)
        self.assertEqual(c.counts["hardware_primary_flat_unknown_same_period"], 4)
        self.assertEqual(c.counts["software_alternate_zero"], 2)
        self.assertEqual(c.counts["hardware_only_increased_end_run"], 1)

    def test_source_switch_and_gaps(self):
        c = replay.Comparison()
        for row in (record(1, 75, marker=0), record(2, 88, 4), record(3, 89, 1),
                    record(4, 12), record(6, 13), record(7, 14, index=10)):
            c.observe("a", row)
        self.assertEqual(c.counts["source_switches"], 1)
        self.assertEqual(c.counts["discontinuities"], 2)
        self.assertEqual(c.counts["software_primary_decreases"], 2)
        self.assertEqual(c.counts["software_primary_pairs"], 0)

    def test_bad_markers_and_wrong_revision(self):
        c = replay.Comparison()
        for row in (record(1, 4), record(2, 5, 3, 0), record(3, 9, 0, 17), record(4, 8)):
            c.observe("a", row)
        self.assertEqual(c.counts, Counter(records=4, records_inconsistent=1,
                         records_unsupported=1, records_software_primary=2,
                         software_primary_gait_walk=2, software_alternate_zero=2))
        with self.assertRaises(ValueError):
            c.observe("a", bytes(112))

    def test_archive_boundaries_crc_and_no_row_export(self):
        a, b = [build_frame(record(i, 12345, 45, code=255)) for i in (1000001, 1000002)]
        out = replay.audit(archive(capture(a[:20], a[20:]), capture(b)))
        self.assertEqual(out["wire_crc_verified"], 2)
        self.assertEqual(out["occurrences"]["software_primary_gait_sentinel"], 2)
        self.assertNotIn("same_delta", out["occurrences"])
        for s in ("private-", "1000001", "12345", "fd4b0005"):
            self.assertNotIn(s, json.dumps(out))
        for bad in (a[:-1], a[:-1] + bytes([a[-1] ^ 1]), b""):
            with self.assertRaises(ValueError):
                replay.audit(archive(capture(bad)))

    def test_observer_does_not_change_legacy_counts_or_use_mirrors(self):
        row = record(3, 412)
        data = b"".join(json.dumps({"uuid": "a", key: build_frame(row).hex()}).encode() +
                        b"\n" for key in ("chunk", "frame"))
        original = read_member(io.BytesIO(data), ".jsonl")
        seen = []
        new = read_member(io.BytesIO(data), ".jsonl",
                          wire_observer=lambda route, inner: seen.append((route, inner)))
        self.assertEqual(seen, [("a", row)])
        self.assertEqual(new.counts, original.counts)
        self.assertEqual(new.histograms, original.histograms)


if __name__ == "__main__":
    unittest.main()
