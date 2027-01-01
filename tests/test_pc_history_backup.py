"""Constructed offline history fixtures; no Bluetooth or trim."""
import json
from contextlib import closing
from pathlib import Path
import sqlite3
import tempfile
import unittest

from tools import pc_history_backup as m
from whoop.crc import crc16_modbus
from whoop.framing import build_frame
from whoop.gatt import GEN5


def incoming(inner):
    wire = bytearray(build_frame(inner))
    wire[4:6] = b"\x01\x00"
    wire[6:8] = crc16_modbus(wire[:6]).to_bytes(2, "little")
    return bytes(wire)


def fixture(*, declared=3, duplicate=False, corrupt=False, repeat=True,
            missing_end=False, unknown=False, bad_direction=False):
    rows = [{"type": "marker", "marker": "session_start", "model": "MG",
             "hardware": "WS50_r00", "firmware": "50.44.1.0"}]
    def command(op, seq):
        rows.append({"type": "command_tx", "opcode": op, "seq": seq,
                     "frame": build_frame(bytes((0x23, seq, op))).hex()})
    def chunk(wire, uuid=GEN5.data):
        for part in (wire[:7], wire[7:]):
            rows.append({"type": "chunk", "uuid": uuid, "len": len(part),
                         "chunk": part.hex()})
    def receive(inner, uuid=GEN5.data):
        chunk(incoming(inner), uuid)
    command(145, 1)
    body = bytearray(104)
    body[0] = 1
    body[1:5] = (400).to_bytes(4, "little")
    body[14:25] = b"TEST0000001"
    body[79:83] = (13).to_bytes(4, "little")
    body[91:94] = bytes((50,44,1))
    body[102] = 1
    receive(bytes((36, 1, 145, 1, 1)) + body, GEN5.cmd_from)
    command(22, 2)
    receive(bytes((36, 2, 22, 2, 1, 11, 0, 0)), GEN5.cmd_from)
    receive(bytes((49, 1, 1)) + bytes(37))
    v18 = bytearray(112)
    v18[:3] = bytes((47,18,128))
    v18[3:7] = (100).to_bytes(4,"little")
    v18[7:11] = (1797000000).to_bytes(4,"little")
    v18[14] = 65
    wire = incoming(v18)
    if corrupt:
        wire = wire[:-1] + bytes((wire[-1] ^ 1,))
    if bad_direction:
        wire = build_frame(v18)
    chunk(wire)
    # Asserted frame mirrors are never accepted as separate transport packets.
    rows.append({"type": "frame", "frame": {"inner": v18.hex()}})
    event = bytes((48, 1, 10, 0)) + bytes(8)
    receive(event)
    receive(event if duplicate else (bytes((52 if unknown else 50,2,2)) + bytes(61)))
    end = bytearray(24)
    end[:3] = bytes((49, 2, 2))
    end[9:13] = declared.to_bytes(4, "little")
    end[13:21] = b"12345678"
    if not missing_end:
        receive(end)
        if repeat:
            receive(end)
    command(20, 3)
    receive(bytes((36,3,20,3,1,0,0,0)), GEN5.cmd_from)
    rows.append({"type": "marker", "marker": "session_end"})
    return b"".join((json.dumps(row)+"\n").encode() for row in rows)


class PCBackupTests(unittest.TestCase):
    def test_complete_burst_fragmentation_and_mirror(self):
        result = m.audit(fixture())
        self.assertEqual(result["repeated_end_markers"], 1)
        self.assertEqual(result["bursts"][0]["declared"], 3)
        self.assertEqual(result["bursts"][0]["types"], {47:1,48:1,50:1})

    def test_invalid_wire_or_burst_rejected(self):
        for kwargs in ({"declared":4}, {"duplicate":True}, {"corrupt":True},
                       {"missing_end":True}, {"unknown":True}, {"bad_direction":True}):
            with self.subTest(kwargs=kwargs), self.assertRaises(ValueError):
                m.audit(fixture(**kwargs))

    def test_durable_bundle_and_wire_replay(self):
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp)/"source.log"
            data = fixture()
            source.write_bytes(data)
            dest = Path(tmp)/"backup"
            result = m.bundle(source, dest)
            self.assertEqual((dest/"original.log").read_bytes(), data)
            self.assertTrue(result["backup_verified"])
            self.assertFalse(result["trim_authorized"])
            self.assertFalse(result["native_import_verified"])
            # sqlite3 connection context managers commit/rollback, not close.
            # Windows cannot remove the temporary DB while its handle is open.
            with closing(sqlite3.connect(dest/"research-history.sqlite")) as db:
                self.assertEqual(db.execute("SELECT COUNT(*) FROM frames").fetchone(), (3,))
            from tools.capture_reader import iter_inner_frames
            replay = list(iter_inner_frames(str(dest/"verified-history.jsonl")))
            self.assertEqual([r[0] for r in replay], [49,47,48,50,49])
            with self.assertRaises(FileExistsError):
                m.bundle(source, dest)


if __name__ == "__main__":
    unittest.main()
