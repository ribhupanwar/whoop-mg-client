"""Fail-closed tests for ambiguous WHOOP Gen5 power-control opcodes."""
import unittest

from whoop.constants import Command, build_command, build_broadcast_hr_command


class PowerOpcodeQuarantineTests(unittest.TestCase):
    def test_both_documented_and_python_power_cycle_values_are_denied(self):
        for opcode in (0x20, 0x21):
            with self.subTest(opcode=opcode):
                with self.assertRaises(ValueError):
                    build_command(opcode)

    def test_destructive_commands_remain_denied(self):
        for opcode in (Command.FORGET_BONDS, Command.FORCE_TRIM, Command.POWER_CYCLE_STRAP):
            with self.subTest(opcode=opcode):
                with self.assertRaises(ValueError):
                    build_command(opcode)

    def test_known_hr_command_is_unaffected(self):
        self.assertEqual(build_broadcast_hr_command(True), bytes((0x23, 0x00, 0x0E, 0x01)))


if __name__ == "__main__":
    unittest.main()
