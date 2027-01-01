"""Independent stale response correlation challenge; no real device."""
import asyncio
import unittest
from types import SimpleNamespace
from unittest.mock import AsyncMock

from whoop.gatt import GEN5
from whoop.windows_bridge import (
    PendingAckTracker, BridgeState, WhoopWindowsBridgeSession, CMD_GET_DATA_RANGE,
)
from tests.test_pc_history_backup import incoming


def reply(opcode, origin, result=1):
    return bytes([0x24, 87, opcode, origin, result])


class BridgeCommandCorrelationTests(unittest.IsolatedAsyncioTestCase):
    async def test_stale_nonzero_origin_cannot_resolve_new_same_opcode_waiter(self):
        tracker = PendingAckTracker()
        old = tracker.expect(0x43, 18)
        tracker.cancel(old)
        current = tracker.expect(0x43, 19)
        stale = tracker.on_command_response(reply(0x43, 18))
        self.assertEqual(stale.origin_seq, 18)
        self.assertEqual(len(tracker.acks_received), 1)  # diagnostics retained
        self.assertFalse(current.done())
        tracker.on_command_response(reply(0x43, 19, 2))  # pending is provisional
        self.assertFalse(current.done())
        actual = tracker.on_command_response(reply(0x43, 19))
        self.assertIs(await current, actual)
        self.assertEqual(actual.origin_seq, 19)

    async def test_existing_zero_origin_single_waiter_fallback_only(self):
        tracker = PendingAckTracker()
        single = tracker.expect(0x22, 19)
        ack = tracker.on_command_response(reply(0x22, 0))
        self.assertIs(await single, ack)  # preserve documented compatibility
        one = tracker.expect(0x22, 20)
        two = tracker.expect(0x22, 21)
        tracker.on_command_response(reply(0x22, 0))
        self.assertFalse(one.done())
        self.assertFalse(two.done())
        tracker.cancel(one)
        tracker.cancel(two)
        # Exact zero sequence after UInt8 wrap still has priority.
        zero = tracker.expect(0x22, 0)
        next_one = tracker.expect(0x22, 1)
        exact = tracker.on_command_response(reply(0x22, 0))
        self.assertIs(await zero, exact)
        self.assertFalse(next_one.done())
        tracker.cancel(next_one)

    async def test_stale_nonzero_response_times_out_actual_send_wrapper(self):
        state = BridgeState()
        async def mock_write(_uuid, _frame, *, response):
            # Feed CRC-valid stale reply in actual production notification path.
            state.ingest_notification(GEN5.cmd_from, incoming(reply(CMD_GET_DATA_RANGE, 18)))
        transport = SimpleNamespace(services=None, is_connected=True,
                                    write_gatt_char=AsyncMock(side_effect=mock_write))
        session = WhoopWindowsBridgeSession(transport, state,
                                             ack_timeout=0.01, command_spacing=0)
        result = await session.send_command_and_await_ack(CMD_GET_DATA_RANGE, seq=19)
        self.assertIsNone(result)
        transport.write_gatt_char.assert_awaited_once()
        self.assertEqual(state.ack_tracker.acks_received[-1].origin_seq, 18)
        self.assertEqual(state.ack_tracker._waiters, [])


if __name__ == "__main__":
    unittest.main()
