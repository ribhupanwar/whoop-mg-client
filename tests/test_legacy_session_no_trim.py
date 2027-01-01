"""Fail-closed legacy session regression. Real BLE network is never used."""
import asyncio
import contextlib
import importlib.util
import io
from pathlib import Path
import sys
import tempfile
import types
import unittest
from unittest.mock import AsyncMock, patch

from tests.test_pc_history_backup import incoming
from whoop.constants import Command
from whoop.framing import parse_frame
from whoop.gatt import GEN5


def load_legacy():
    # Legacy module imports Bleak eagerly; give it inert types and a mocked
    # transport so this regression never requires adapter/OS dependencies.
    fake = types.ModuleType("bleak")
    fake.BleakClient = object
    fake.BleakScanner = object
    errors = types.ModuleType("bleak.exc")
    errors.BleakError = RuntimeError
    spec = importlib.util.spec_from_file_location(
        "legacy_session_under_test", Path(__file__).resolve().parents[1] / "session.py")
    module = importlib.util.module_from_spec(spec)
    with patch.dict(sys.modules, {"bleak": fake, "bleak.exc": errors}):
        spec.loader.exec_module(module)
    return module


def end(count=5, token=b"SYNTHACK"):
    payload = bytearray(24)
    payload[:3] = b"\x31\x01\x02"
    payload[9:13] = count.to_bytes(4, "little")
    payload[13:21] = token
    return bytes(payload)


class LegacySessionNoTrimTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.mod = load_legacy()

    async def test_end_markers_are_retained_but_never_authorize_legacy_ack(self):
        transport = types.SimpleNamespace(write_gatt_char=AsyncMock())
        with tempfile.TemporaryDirectory() as td:
            path = Path(td) / "synthetic.log"
            session = self.mod.Session(transport, path, raw_capture=True)
            try:
                with contextlib.redirect_stdout(io.StringIO()):
                    # Unscoped END on wrong route, zero-record marker, repeat,
                    # and a synthetically matched scoped event-only burst.
                    for route, inner in [
                        (GEN5.events, end()),
                        (GEN5.data, end(count=0)),
                        (GEN5.data, end(count=0)),
                        (GEN5.data, bytes([0x31, 0, 1]) + bytes(37)),
                        (GEN5.data, bytes([0x30, 1, 10, 0]) + bytes(8)),
                        (GEN5.data, end(count=1)),
                    ]:
                        packet = incoming(inner)
                        session._on_notify(route)(None, bytearray(packet))
                self.assertEqual(session.history_end_markers_observed, 4)
                self.assertEqual(session.acks_sent, 0)
                self.assertEqual(len(session.frames), 6)
                transport.write_gatt_char.assert_not_awaited()
            finally:
                session.close()
            self.assertIn("SYNTHACK".encode().hex(), path.read_text())

    async def test_direct_api_history_request_and_trim_blocked_before_transport(self):
        transport = types.SimpleNamespace(write_gatt_char=AsyncMock())
        with tempfile.TemporaryDirectory() as td:
            session = self.mod.Session(transport, Path(td) / "synthetic.log")
            try:
                for opcode in (Command.SEND_HISTORICAL_DATA, Command.HISTORICAL_DATA_RESULT, 0x17):
                    with self.subTest(opcode=opcode), self.assertRaises(ValueError):
                        await session.send(opcode, b"\x01SYNTHACK")
                transport.write_gatt_char.assert_not_awaited()
                self.assertEqual(session.seq, 1)
                # Existing explicit non-history workflow remains usable.
                with patch.object(self.mod, "COMMAND_SPACING_S", 0), contextlib.redirect_stdout(io.StringIO()):
                    await session.send(Command.HELLO_GEN5, b"\x01")
                transport.write_gatt_char.assert_awaited_once()
                wire = transport.write_gatt_char.await_args.args[1]
                self.assertEqual(parse_frame(wire)[2], Command.HELLO_GEN5)
            finally:
                session.close()

    async def test_default_legacy_history_mode_fails_before_scan(self):
        scan = AsyncMock()
        with patch.object(self.mod, "find_band", scan), patch.object(sys, "argv", ["session.py", "--seconds", "60"]), contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit) as error:
                await self.mod.main()
        self.assertEqual(error.exception.code, 2)
        scan.assert_not_awaited()


if __name__ == "__main__":
    unittest.main()
