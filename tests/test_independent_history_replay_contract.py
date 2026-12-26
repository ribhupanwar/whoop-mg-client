"""Synthetic independent Gen5 replay contracts; no third-party capture bytes.

External oracle: ciaran-png/ha-whoop-ble, v0.3.2, d55f5d5 (2026-12-24)
reported 41 matched capture windows and 40 ordered positive acknowledgements.
Here all tokens, events and sensor bytes are constructed locally. An offline
backup is not authority to ACK a band.
"""
from contextlib import closing
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest

from tests.test_pc_history_backup import fixture, incoming
from tools import pc_history_backup
from whoop.gatt import GEN5
from whoop.packets import decode_event
from whoop.windows_bridge import BridgeState


def event(seq, eid, *, stamp=1_800_000_000, subsec=0):
    # Gen5 event envelope: type, transport seq, u16 event ID, epoch,
    # Q15 subsecond and zero-length body.
    return (bytes([0x30, seq]) + eid.to_bytes(2, "little") +
            stamp.to_bytes(4, "little") + subsec.to_bytes(2, "little") + bytes(2))


def data_record(index, stamp):
    inner = bytearray(112)
    inner[:3] = b"\x2f\x12\x80"
    inner[3:7] = index.to_bytes(4, "little")
    inner[7:11] = stamp.to_bytes(4, "little")
    inner[14] = 68
    return bytes(inner)


def capture_fixture(*, windows=41, defect=None):
    # Reuse STRAP's existing synthetic identity/correlation setup only.
    # No proprietary or public third-party payloads are imported.
    rows = [json.loads(line) for line in fixture().splitlines()]
    # HELLO + matching SEND command replies precede first START.
    index = next(i for i, r in enumerate(rows) if r.get("type") == "chunk" and
                 r.get("uuid") == GEN5.data)
    rows = rows[:index]

    def receive(inner, route=GEN5.data):
        w = incoming(inner)
        for fragment in (w[:7], w[7:]):
            rows.append({"type": "chunk", "uuid": route,
                         "len": len(fragment), "chunk": fragment.hex()})

    expected_rows = []
    expected_tokens = []
    for i in range(windows):
        t = 1_800_000_000 + i
        first_event = event(11, 10, stamp=t, subsec=100)
        second_event = event(11, 10, stamp=t, subsec=101)
        # Live event precedes mirror in archive on distinct characteristic.
        receive(first_event, GEN5.events)
        receive(bytes([0x31, i, 1]) + bytes(37))
        rec = data_record(1 + i, t)
        # Live packet on data route interleaved within the same burst.
        receive(bytes([0x28]) + bytes(15))
        receive(rec)
        receive(first_event)
        receive(first_event if defect == "duplicate" and i == 0 else second_event)
        receive(event(12, 9, stamp=t + 1), GEN5.events)
        if defect == "unknown" and i == 0:
            receive(bytes([0x34]) + bytes(15))
        if defect == "partial_suffix" and i == 0:
            # Do not certify a later partial pass by unioning distinct frames.
            count = 4
        else:
            count = 3
        end = bytearray(24)
        end[:3] = bytes([0x31, i, 2])
        end[9:13] = count.to_bytes(4, "little")
        token = (10_000 + i).to_bytes(8, "little")
        end[13:21] = token
        receive(end)
        receive(end)  # repeated marker is not a second burst
        expected_rows.extend([rec, first_event, second_event])
        expected_tokens.append(token.hex())
    rows.append({"type": "marker", "marker": "session_end"})
    return b"".join((json.dumps(row) + "\n").encode() for row in rows), expected_rows, expected_tokens


class IndependentHistoryReplayContractTests(unittest.TestCase):
    def test_41_scoped_windows_exclude_live_interleave_and_preserve_distinct_events(self):
        data, expected, tokens = capture_fixture()
        result = pc_history_backup.audit(data)
        self.assertEqual([b["token"] for b in result["bursts"]], tokens)
        self.assertEqual(len(result["bursts"]), 41)
        self.assertEqual(result["repeated_end_markers"], 41)
        self.assertEqual([b["declared"] for b in result["bursts"]], [3] * 41)
        actual = [inner for b in result["bursts"] for inner, _ in b["frames"]]
        self.assertEqual(actual, expected)
        # Equal event ID, sequence and whole second; distinct subsecond bytes
        # remain distinct exact archive frames, rather than time-only dedup.
        self.assertNotEqual(actual[1], actual[2])
        self.assertEqual(decode_event(actual[1]).unix, decode_event(actual[2]).unix)
        self.assertNotEqual(decode_event(actual[1]).subsec_q15, decode_event(actual[2]).subsec_q15)

    def test_40_token_backup_durable_exact_order_no_trim_permission(self):
        data, expected, tokens = capture_fixture(windows=40)
        with tempfile.TemporaryDirectory() as td:
            source = Path(td) / "synthetic.log"
            source.write_bytes(data)
            dest = Path(td) / "verified"
            result = pc_history_backup.bundle(source, dest)
            self.assertEqual(result["archived_frames"], 120)
            self.assertTrue(result["backup_verified"])
            self.assertFalse(result["trim_authorized"])
            self.assertFalse(result["native_import_verified"])
            with closing(sqlite3.connect(dest / "research-history.sqlite")) as db:
                self.assertEqual([r[0] for r in db.execute("SELECT token FROM bursts ORDER BY rowid")], tokens)
                self.assertEqual([r[0] for r in db.execute("SELECT inner FROM frames ORDER BY rowid")], expected)
            self.assertEqual((dest / "original.log").read_bytes(), data)

    def test_duplicate_unknown_and_partial_bursts_do_not_authorize_backup(self):
        for defect in ("duplicate", "unknown", "partial_suffix"):
            with self.subTest(defect=defect), tempfile.TemporaryDirectory() as td:
                source = Path(td) / "synthetic.log"
                source.write_bytes(capture_fixture(windows=2, defect=defect)[0])
                dest = Path(td) / "verified"
                with self.assertRaises(ValueError):
                    pc_history_backup.bundle(source, dest)
                self.assertFalse(dest.exists())

    def test_archived_events_preserved_without_rewinding_windows_bridge_live_state(self):
        state = BridgeState()
        live = []
        archived_readings = []
        rows = []
        state.on_event_reading = live.append
        state.on_archived_event_reading = archived_readings.append
        # Intercept log writes only; invoke actual decoder + state handler.
        state._write = rows.append
        def feed(payload, route):
            frame = incoming(payload)
            state.ingest_notification(route, frame[:7])
            state.ingest_notification(route, frame[7:])
        live_on = event(1, 9, subsec=1)
        live_charge_off = event(2, 8, subsec=2)
        feed(live_on, GEN5.events)
        feed(live_charge_off, GEN5.events)
        self.assertIs(state.wrist_on, True)
        self.assertIs(state.charging, False)
        archive = [event(3, 10), event(4, 7), event(5, 14, subsec=1),
                   event(5, 14, subsec=2), event(6, 21)]
        for payload in archive:
            feed(payload, GEN5.data)
            self.assertIs(state.wrist_on, True)
            self.assertIs(state.charging, False)
        self.assertEqual(len(live), 2)
        self.assertEqual(len(archived_readings), 5)
        self.assertTrue(all(r["event_source"] == "historical_data" for r in archived_readings))
        observed = [bytes.fromhex(row["frame"]["inner"]) for row in rows if row.get("type") == "frame"]
        self.assertEqual(observed, [live_on, live_charge_off, *archive])
        self.assertEqual(state.parsed_packet_types["0x30"], 7)
        feed(event(7, 10), GEN5.cmd_from)
        self.assertIs(state.wrist_on, True)
        self.assertEqual(len(live), 2)
        self.assertEqual(len(archived_readings), 5)
        decoded = [r for r in rows if r.get("kind") == "event"]
        self.assertEqual([r["event_source"] for r in decoded],
                         ["live_event"] * 2 + ["historical_data"] * 5 + ["unknown_route"])
        feed(event(7, 10), GEN5.events)
        self.assertIs(state.wrist_on, False)
        self.assertEqual(len(live), 3)


if __name__ == "__main__":
    unittest.main()
