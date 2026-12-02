import unittest
from whoop.accuracy.gen5_inner_response import (
    parse_command, parse_response_candidate, response_matches
)


class Gen5InnerResponseTests(unittest.TestCase):
    def test_counter_shifts_payload_offset(self):
        cmd = parse_command(bytes.fromhex("23 4A 0B"))
        rsp = parse_response_candidate(bytes.fromhex("24 4A 0B 09 01 80 0D 00 00"))
        self.assertEqual(rsp.counter, 9)
        self.assertEqual(rsp.status, 1)
        self.assertEqual(rsp.payload, bytes.fromhex("80 0D 00 00"))
        self.assertTrue(response_matches(cmd, rsp))

    def test_wrong_sequence_or_opcode_rejected(self):
        cmd = parse_command(bytes.fromhex("23 4A 0B"))
        rsp = parse_response_candidate(bytes.fromhex("24 4B 0B 09 01"))
        self.assertFalse(response_matches(cmd, rsp))

    def test_short_response_rejected(self):
        with self.assertRaises(ValueError):
            parse_response_candidate(bytes.fromhex("24 01 0B 00"))


if __name__ == "__main__":
    unittest.main()
