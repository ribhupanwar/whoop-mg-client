"""Constructed policy and cleanup tests; never connect to BLE."""
import json
from pathlib import Path
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock, patch

from tools import capture_missing_r22 as m


class R22PolicyTests(unittest.TestCase):
    def test_master_body_exact_named_interface(self):
        for value in (1, 2):
            b = m.set_master_body(value)
            self.assertEqual(len(b), 65)
            self.assertEqual(b[0], 1)
            self.assertEqual(b[1:33], b"enable_r22_packets".ljust(32, b"\0"))
            self.assertEqual(b[33:65], str(value).encode().ljust(32, b"\0"))
        for bad in (-1, 0, 3, 255, "1", None):
            with self.assertRaises(ValueError):
                m.set_master_body(bad)

    def test_recovery_journal_is_exclusive_and_exact(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "pending.json"
            m.create_pending(p)
            m.check_pending(p)
            self.assertEqual(json.loads(p.read_text()), m.JOURNAL)
            with self.assertRaises(FileExistsError):
                m.create_pending(p)
            p.write_text(json.dumps({**m.JOURNAL, "original": 0}))
            with self.assertRaises(RuntimeError):
                m.check_pending(p)

    def test_recent_history_guard(self):
        self.assertTrue(m.baseline_recent({"latest_record_unix": 999}, 1000, False))
        self.assertFalse(m.baseline_recent({"latest_record_unix": 800}, 1000, False))
        self.assertFalse(m.baseline_recent({"latest_record_unix": 1011}, 1000, False))
        self.assertFalse(m.baseline_recent({"latest_record_unix": None}, 1000, False))
        self.assertTrue(m.baseline_recent({}, 1000, True))

    def test_historical_wrist_event_preserved_but_not_current_state(self):
        # Exact Type-48 shape observed in the owner capture:
        # historical WRIST_OFF preceded the successful current HELLO.
        state = m.R22State()
        state.wrist_on = True
        state.charging = False
        state.phase = "baseline"
        event = bytes.fromhex("30f40a00b8461c6b51180000")
        state._handle_inner(m.GEN5.data.lower(), "fd4b0005_data", event, 28.1626)
        self.assertTrue(state.wrist_on)
        self.assertFalse(state.charging)
        self.assertEqual(state.parsed_packet_types["0x30"], 1)
        # A notification on the live events channel remains authoritative.
        state._handle_inner(m.GEN5.events.lower(), "fd4b0004_evt", event, 29.0)
        self.assertFalse(state.wrist_on)

    def test_duplicate_history_is_not_fresh_sensor_evidence(self):
        state = m.R22State()
        state.phase = "baseline"
        record = bytearray(112)
        record[0:2] = bytes((47, 18))
        record[3:7] = (42).to_bytes(4, "little")
        record[7:11] = (1797191434).to_bytes(4, "little")
        record = bytes(record)
        with patch.object(m.BridgeState, "_handle_inner"):
            state._handle_inner(m.GEN5.data.lower(), "fd4b0005_data", record, 1.0)
            state.phase = "enabled"
            state.fresh_cutoff = 1797191594
            state._handle_inner(m.GEN5.data.lower(), "fd4b0005_data", record, 2.0)
            state._handle_inner(m.GEN5.data.lower(), "fd4b0005_data", record, 3.0)
            base, result = state.snapshot("baseline"), state.snapshot("enabled")
            self.assertEqual(result["history_unique_records"], 1)
            self.assertEqual(result["history_duplicate_records"], 1)
            self.assertEqual(result["history_replayed_from_baseline"], 1)
            self.assertEqual(result["history_after_cutoff"], 0)
            self.assertEqual(m.classify_emission(base, result), "inconclusive_stale_history_replay")
            # A different post-enable V18 demonstrates fresh history access,
            # not a positive or negative proof of R22 generation.
            later = bytearray(record)
            later[7:11] = (1797191600).to_bytes(4, "little")
            state._handle_inner(m.GEN5.data.lower(), "fd4b0005_data", bytes(later), 4.0)
            result = state.snapshot("enabled")
            self.assertEqual(result["history_after_cutoff"], 1)
            self.assertEqual(m.classify_emission(base, result), "fresh_history_no_r22_observed")

    def test_repeated_end_detects_stall_but_new_data_resets_it(self):
        state = m.R22State()
        state.phase = "enabled"
        end = bytes.fromhex("31630297f71e6b3d0a62000000664e010012000000000000")
        with patch.object(m.BridgeState, "_handle_inner"):
            for t in range(3):
                state._handle_inner(m.GEN5.data.lower(), "fd4b0005_data", end, float(t))
            self.assertEqual(state.snapshot("enabled")["history_end_repeats_without_progress"], 2)
            state._handle_inner(m.GEN5.data.lower(), "fd4b0005_data", bytes((50, 0, 2)), 4.0)
            self.assertEqual(state.snapshot("enabled")["history_end_repeats_without_progress"], 0)
            state._handle_inner(m.GEN5.data.lower(), "fd4b0005_data", end, 5.0)
            self.assertEqual(state.snapshot("enabled")["history_end_repeats_without_progress"], 0)

    def test_tracking_overflow_is_inconclusive(self):
        state = m.R22State()
        state.phase = "baseline"
        with patch.object(m.BridgeState, "_handle_inner"), patch.object(m, "MAX_TRACKED_HISTORY_PER_PHASE", 1):
            for timestamp in (1797191433, 1797191434):
                record = bytearray(112)
                record[0:2] = bytes((47, 18))
                record[7:11] = timestamp.to_bytes(4, "little")
                state._handle_inner(m.GEN5.data.lower(), "fd4b0005_data", bytes(record), 1.0)
        self.assertFalse(state.snapshot("baseline")["history_tracking_complete"])
        self.assertEqual(m.classify_emission(state.snapshot("baseline"), state.snapshot("enabled")),
                         "inconclusive_tracking_incomplete")

    def test_exact_model_hardware_firmware_and_serial(self):
        session = fake_session()
        m.attest(session)
        for key, bad in (("model", "5.0"), ("firmware_revision", "other"),
                         ("hardware_revision", "other")):
            info = dict(session.dis_info)
            session.dis_info[key] = bad
            with self.assertRaises(RuntimeError):
                m.attest(session)
            session.dis_info = info
        session.state.hello_info["serial_redacted"] = "******9325"
        with self.assertRaises(RuntimeError):
            m.attest(session)


def fake_session():
    state = SimpleNamespace(
        wrist_on=True, charging=False,
        hello_info={"ts_seconds": 1797014040, "battery_pct": 38.0,
                    "serial_redacted": "******7175", "firmware_version": "50.44.1.0"},
        data_range_info=None, marker=Mock())
    return SimpleNamespace(
        dis_info={"model": "MG", "firmware_revision": "50.44.1.0", "hardware_revision": "WS50_r00"},
        state=state, client=SimpleNamespace(is_connected=True),
        probe_r22_readback=AsyncMock(return_value={"readings": {
            k: {"status": "readback", "stored_policy": v} for k, v in m.EXPECTED.items()}}),
        send_command_and_await_ack=AsyncMock(return_value=SimpleNamespace(is_success=True)))


class R22CleanupTests(unittest.IsolatedAsyncioTestCase):
    async def test_restore_keeps_pending_if_readbacks_disagree(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "pending.json"
            m.create_pending(p)
            session = fake_session()
            with patch.object(m, "set_master", new=AsyncMock(return_value=True)), \
                    patch.object(m, "get_master", new=AsyncMock(side_effect=[2, 1])), \
                    patch.object(m.asyncio, "sleep", new=AsyncMock()):
                self.assertFalse(await m.restore(session, p))
            self.assertTrue(p.exists())

    async def test_restore_removes_pending_only_after_ack_and_two_reads(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "pending.json"
            m.create_pending(p)
            session = fake_session()
            set_command = AsyncMock(return_value=True)
            get_command = AsyncMock(side_effect=[2, 2])
            with patch.object(m, "set_master", new=set_command), \
                    patch.object(m, "get_master", new=get_command), \
                    patch.object(m.asyncio, "sleep", new=AsyncMock()):
                self.assertTrue(await m.restore(session, p))
            set_command.assert_awaited_once_with(session, 2)
            self.assertEqual(get_command.await_count, 2)
            self.assertFalse(p.exists())

    async def test_failed_enable_still_restores_original(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "pending.json"
            session = fake_session()
            baseline = {"latest_record_unix": session.state.hello_info["ts_seconds"],
                        "r22_shapes": {}, "r22_valid_records": 0}
            set_command = AsyncMock(side_effect=[False, True])
            with patch.object(m, "peek", new=AsyncMock(return_value=baseline)), \
                    patch.object(m, "set_master", new=set_command), \
                    patch.object(m, "get_master", new=AsyncMock(side_effect=[2, 2])), \
                    patch.object(m.asyncio, "sleep", new=AsyncMock()):
                with self.assertRaisesRegex(RuntimeError, "SET 1"):
                    await m.run_experiment(session, p, 90)
            self.assertEqual([c.args[1] for c in set_command.await_args_list], [1, 2])
            self.assertFalse(p.exists())

    async def test_stale_baseline_never_changes_settings(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "pending.json"
            session = fake_session()
            stale = {"latest_record_unix": 1, "r22_shapes": {}, "r22_valid_records": 0}
            set_command = AsyncMock()
            with patch.object(m, "peek", new=AsyncMock(return_value=stale)), \
                    patch.object(m, "set_master", new=set_command):
                with self.assertRaisesRegex(RuntimeError, "Sync normally first"):
                    await m.run_experiment(session, p, 90)
            set_command.assert_not_awaited()
            self.assertFalse(p.exists())

    async def test_changed_original_policy_never_changes_settings(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "pending.json"
            session = fake_session()
            report = await session.probe_r22_readback()
            report["readings"][m.MASTER]["stored_policy"] = 1
            set_command = AsyncMock()
            with patch.object(m, "set_master", new=set_command):
                with self.assertRaisesRegex(RuntimeError, "differs"):
                    await m.run_experiment(session, p, 90)
            set_command.assert_not_awaited()
            self.assertFalse(p.exists())


if __name__ == "__main__":
    unittest.main()
