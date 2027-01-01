import io
import json
import struct
import tempfile
import unittest
import zipfile
from pathlib import Path

from tools.research.wad_raw_overlap_v51 import Q, audit, epoch, json_records, scan_records
from whoop import compact_capture
from whoop.crc import crc16_modbus, crc32

START = epoch("2026-12-12 00:00:00", "UTC")
IV = [(START*Q, (START+20)*Q)]


def wire(i, *, sub=0, packet=43, rail=False, bad_crc=False, unix=None):
    b = bytearray(1232)
    b[:2] = bytes((packet, 21))
    struct.pack_into("<IIH", b, 3, i, START+i if unix is None else unix, sub)
    b[13:20] = bytes((4,100,0,100,0,3,0))
    b[620:632] = bytes((100,0,100,0,5,2,0,0,0,0,0,0))
    if rail:
        struct.pack_into("<h", b, 20, -32768)
    h = struct.pack("<BBHBB", 0xaa, 1, len(b)+4, 0, 0)
    return h + struct.pack("<H", crc16_modbus(h)) + b + struct.pack("<I", crc32(b) ^ int(bad_crc))


def chunk(b, route="fd4b0005"):
    return "chunk", route, b


class RawOverlapTests(unittest.TestCase):
    def test_profile_and_continuity(self):
        c,t,q = scan_records([chunk(wire(i)) for i in range(20)], IV)
        self.assertEqual((c["qualified_route_blocks"], c["disjoint_10_block_route_windows"], c["longest_route_run_blocks"],t,q),(20,2,20,{0},{0}))

    def test_duplicate_conflict_rail_boundary(self):
        rows = [chunk(wire(i, rail=i==4, sub=1 if i==19 else 0)) for i in range(20)]
        rows += [chunk(wire(0,packet=47)), chunk(wire(9,sub=1))]
        c,_,_ = scan_records(rows, IV)
        self.assertEqual((c["equivalent_duplicate_occurrences"],c["conflicted_route_seconds"],c["rejected_profile_route_seconds"],c["r21_partial_boundary_occurrences"],c["qualified_route_blocks"]),(1,1,1,1,17))

    def test_observer_receives_wire_r21_only_without_intervals(self):
        seen = []
        b = wire(0)
        c, touched, qualified = scan_records([chunk(b), ("mirror",None,None), chunk(wire(1,bad_crc=True))], [], observe_r21=seen.append)
        self.assertEqual(seen, [b[8:-4]])
        self.assertEqual(c["r21_wire_occurrences"], 1)
        self.assertFalse(touched or qualified)

    def test_crc_and_fragment(self):
        b = wire(0)
        c,_,_ = scan_records([chunk(b[:13]),chunk(b[13:]),chunk(wire(1,bad_crc=True))], IV)
        self.assertEqual(c["qualified_route_blocks"],1)
        self.assertGreater(c["wire_crc_or_length_failures"],0)

    def test_mirrors_outbound_and_nonprotocol(self):
        raw=wire(0).hex()
        data=[{"uuid":"fd4b0005","chunk":raw},{"frame":{"inner":raw}},
              {"type":"command_tx","uuid":"fd4b0005","chunk":raw},{"uuid":"2a37","chunk":raw},
              {"event":"frame","inner_hex":raw},{"event":"notify","uuid":"fd4b0005","hex":wire(1).hex()}]
        c,_,_=scan_records(json_records(io.BytesIO("\n".join(map(json.dumps,data)).encode())),IV)
        self.assertEqual((c["qualified_route_blocks"],c["mirror_records"],c["ignored_records"],c["unscoped_records"]),(2,2,1,1))

    def test_no_stitch_across_route_or_boundary(self):
        c,_,_=scan_records([chunk(wire(i)) for i in range(5)]+[("boundary",None,None)]+[chunk(wire(i)) for i in range(5,10)]+[chunk(wire(i),"fd4b0003") for i in range(10,15)],IV)
        self.assertEqual((c["qualified_route_blocks"],c["disjoint_10_block_route_windows"],c["longest_route_run_blocks"]),(15,0,5))

    def test_timezone_and_adjacent_intervals(self):
        self.assertEqual(epoch("2026-12-12 05:30:00","UTC+05:30"),START)
        iv=[(START*Q,(START+1)*Q),((START+1)*Q,(START+2)*Q)]
        c,t,q=scan_records([chunk(wire(0,sub=1))],iv)
        self.assertEqual((c["r21_partial_boundary_occurrences"],t,q),(1,{0,1},set()))

    def test_real_zip_streaming_formats(self):
        with tempfile.TemporaryDirectory() as folder:
            w,d=Path(folder)/"w.zip",Path(folder)/"d.zip"
            with zipfile.ZipFile(w,"w") as z:
                z.writestr("workouts.csv","Workout start time,Workout end time,Cycle timezone\n2026-12-12 00:00:00,2026-12-12 00:00:20,UTC\n")
            with zipfile.ZipFile(d,"w") as z:
                z.writestr("captures/a.jsonl","\n".join(json.dumps({"uuid":"fd4b0005","chunk":wire(i).hex()}) for i in range(5)))
                z.writestr("captures/b.strapcap",compact_capture.MAGIC+b"".join(compact_capture.encode_record(1,"fd4b0005",i,wire(i)) for i in range(5,10)))
                z.writestr("other/ignored.jsonl","invalid")
            before=d.read_bytes()
            r=audit(w,d)
            self.assertEqual(r["replayed_files"],{".jsonl":1,".strapcap":1})
            self.assertEqual((r["counts"]["qualified_route_blocks"],r["counts"].get("disjoint_10_block_route_windows",0)),(10,0))
            self.assertTrue(r["strict_selected_streams_clean"])
            self.assertEqual(before,d.read_bytes())

    def test_compact_failure_not_complete(self):
        with tempfile.TemporaryDirectory() as folder:
            w,d=Path(folder)/"w.zip",Path(folder)/"d.zip"
            with zipfile.ZipFile(w,"w") as z:
                z.writestr("workouts.csv","Workout start time,Workout end time,Cycle timezone\n2026-12-12 00:00:00,2026-12-12 00:00:20,UTC\n")
            with zipfile.ZipFile(d,"w") as z:
                z.writestr("captures/torn.strapcap",compact_capture.MAGIC+b"x")
            r=audit(w,d)
            self.assertFalse(r["strict_selected_streams_clean"])
            self.assertEqual(r["failed_files"],{".strapcap":1})


if __name__ == "__main__":
    unittest.main()
