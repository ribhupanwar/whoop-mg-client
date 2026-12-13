"""Hardware-free regression for WG50 50.43.1.0 experimental 0x3F rejection.

Captured hardware: response inner 24 8b 3f 02 03 00 00 00.
No production allowlist change. This is a firmware-specific negative fixture.
"""
import asyncio
import unittest

from whoop.constants import CommandResult, parse_inner_command_response
from whoop.windows_bridge import PendingAckTracker, build_verified_command_frame


class TestWg50OpticalNegativeFixture(unittest.TestCase):
    def test_hardware_response_is_unsupported_not_success(self):
        raw = bytes.fromhex("248b3f0203000000")
        parsed = parse_inner_command_response(raw)
        self.assertIsNotNone(parsed)
        self.assertEqual(parsed["cmd"], 0x3F)
        self.assertEqual(parsed["origin_seq"], 2)
        self.assertEqual(parsed["result"], CommandResult.UNSUPPORTED)
        self.assertFalse(parsed["is_success"])

    def test_correlated_waiter_resolves_unsupported(self):
        async def check():
            tracker = PendingAckTracker()
            waiter = tracker.expect(0x3F, 2)
            ack = tracker.on_command_response(bytes.fromhex("248b3f0203000000"))
            self.assertIsNotNone(ack)
            self.assertEqual(ack.result_name, "UNSUPPORTED")
            self.assertFalse(ack.is_success)
            self.assertIs(await asyncio.wait_for(waiter, 0.1), ack)
        asyncio.run(check())

    def test_production_bridge_refuses_experimental_opcode(self):
        with self.assertRaises(ValueError):
            build_verified_command_frame(0x3F, body=b"\x01", seq=2)


if __name__ == "__main__":
    unittest.main()
