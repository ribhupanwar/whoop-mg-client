"""Synthetic fixtures based on verified SLEEPFLAG literal strings, not patient data."""
import unittest

from tools.firmware_sleepflag_evidence import decode_internal_state, parse_transition


class FirmwareSleepFlagEvidenceTests(unittest.TestCase):
    def test_internal_status_masks_only_the_verified_bits(self):
        for index, name in enumerate(("WAKE", "STILL", "SLEEP", "UP")):
            with self.subTest(state=name):
                self.assertEqual(decode_internal_state(index << 29), name)
                self.assertEqual(decode_internal_state((index << 29) | 0x9FFFFFFF), name)
        for word in (-1, 0x100000000, True, None):
            with self.assertRaises(ValueError):
                decode_internal_state(word)

    def test_complete_transition_shapes(self):
        for old, new, motion, pos in (
            ("WAKE", "STILL", "short", "short"),
            ("STILL", "SLEEP", "long", "long"),
            ("STILL", "WAKE", "short", "long"),
            ("SLEEP", "UP", "short", "long"),
            ("UP", "SLEEP", "long", "long"),
            ("UP", "WAKE", "long", "long"),
        ):
            with self.subTest(old=old, new=new):
                line = (f"92, 12345: SLEEPFLAG: moving from state '{old}' to '{new}', "
                        f"cnt = 11, motion_{motion} = 0.125000, pos_changed_{pos} = 2")
                evidence = parse_transition(line)
                self.assertIsNotNone(evidence)
                self.assertEqual((evidence.from_state, evidence.to_state), (old, new))
                self.assertEqual((evidence.state_count, evidence.position_changes), (11, 2))
                self.assertEqual((evidence.motion_window, evidence.position_window), (motion, pos))
                self.assertEqual(evidence.motion_raw, 0.125)

    def test_partial_unknown_and_malformed_logs_do_not_create_evidence(self):
        valid = ("123: SLEEPFLAG: moving from state 'UP' to 'WAKE', cnt = 21, "
                 "motion_long = 0.500000, pos_changed_long = 8")
        self.assertIsNotNone(parse_transition(valid))
        for invalid in (valid[:-3], valid.replace("'UP'", "'REM'"),
                        valid.replace("motion_long", "motion_short"),
                        valid.replace("0.500000", "nan"),
                        valid.replace("21", "4294967295"),
                        valid + " extra", "SLEEPFLAG: reached invalid state, reverting to state 'WAKE'",
                        "x" * 513):
            self.assertIsNone(parse_transition(invalid))


if __name__ == "__main__":
    unittest.main()
