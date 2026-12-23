import struct
import unittest
import zlib

from tools.benchmark_activity_mg_capture import crc16, reassemble, report
from whoop.records import decode_v21

KEY = "fd4b0005_data"


def records(inner):
    header = b"\xaa\x01" + struct.pack("<H", len(inner)+4) + b"\x01\x00"
    wire = header + struct.pack("<H", crc16(header)) + inner + struct.pack("<I", zlib.crc32(inner))
    return [{"type": "chunk", "char": KEY, "len": len(p), "chunk": p.hex()}
            for p in (wire[:9], wire[9:])] + [{"type": "frame", "frame": {"char": KEY, "inner": inner.hex()}}]


def imu(i, gyro=100, rail=False):
    b = bytearray(1232)
    b[:2] = b"\x2b\x15"
    struct.pack_into("<IIH", b, 3, i, 1000+i, 123)
    b[13:20] = bytes.fromhex("04640064000300")
    struct.pack_into("<HHBB", b, 620, 100, gyro, 5, 2)
    if rail:
        struct.pack_into("<h", b, 632, -32768)
    return bytes(b)


class CaptureTests(unittest.TestCase):
    def test_warmup_and_qualified_windows(self):
        rows = sum((records(imu(i, gyro=0 if i == 0 else 100, rail=i == 1)) for i in range(22)), [])
        r = report(rows)
        self.assertEqual(r["crc_valid_frames"], 22)
        self.assertEqual(r["qualified_windows"], 11)
        self.assertEqual(r["disjoint_qualified_windows"], 2)
        self.assertEqual(r["gyro_rail_vectors"], 1)
        self.assertEqual(r["workouts_persisted"], 0)

    def test_exact_decoder_preserves_lsb_and_absent_gyro(self):
        raw = bytearray(imu(0, gyro=0))
        struct.pack_into("<h", raw, 20, 1)
        historical = decode_v21(bytes(raw))
        exact = decode_v21(bytes(raw), lossless=True)
        self.assertEqual(historical.accel_g[0][0], 0.0002)
        self.assertEqual(exact.accel_g[0][0], 1 / 4096)
        self.assertEqual(exact.gyro_dps, [])
        self.assertIsNone(exact.gyro_rail_sample_count)
        dense = decode_v21(imu(1), lossless=True)
        self.assertEqual(dense.gyro_dps[0], (0, 0, 0))
        self.assertEqual(dense.gyro_rail_sample_count, 0)

    def test_crc_failure(self):
        rows = records(imu(0))
        rows[1]["chunk"] = rows[1]["chunk"][:-2] + ("00" if rows[1]["chunk"][-2:] != "00" else "01")
        with self.assertRaises(ValueError):
            reassemble(rows)

    def test_incomplete_tail(self):
        with self.assertRaises(ValueError):
            reassemble(records(imu(0))[:1])

    def test_mismatched_frame_log(self):
        rows = records(imu(0))
        rows[-1]["frame"]["inner"] = imu(1).hex()
        with self.assertRaises(ValueError):
            reassemble(rows)

    def test_gap_and_duplicate(self):
        for indices in (list(range(5))+list(range(6,11)), list(range(5))+list(range(4,9))):
            r = report(sum((records(imu(i)) for i in indices), []))
            self.assertEqual(r["qualified_windows"], 0)

    def test_empty_capture(self):
        self.assertEqual(report([])["qualified_windows"], 0)


if __name__ == "__main__":
    unittest.main()
