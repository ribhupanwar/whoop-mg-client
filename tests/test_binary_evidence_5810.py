import unittest

from whoop.binary_evidence_5810 import COMMAND_LABELS, EVENT_LABELS, command_label, event_label
from whoop.packets import decode_event


class StaticBinaryEvidenceTests(unittest.TestCase):
    def test_inventory_counts_and_offsets(self):
        self.assertEqual(len(EVENT_LABELS), 38)
        self.assertEqual(len(COMMAND_LABELS), 31)
        self.assertEqual(event_label(103).file_offset, 0xB560670)
        self.assertEqual(command_label(96).label, "Enter HF Hist")
        self.assertEqual(command_label(97).file_offset, 0xB560B28)
        self.assertIsNone(event_label(123))
        self.assertIsNone(event_label(265))

    def test_no_inferred_wear_or_charging(self):
        for eid in (5, 6, 103, 104, 117):
            event = decode_event(bytes([0x30, 0, eid, 0]))
            self.assertIsNotNone(event.static_binary_label)
            self.assertNotIn("on_wrist", event.decoded)
            self.assertNotIn("charging", event.decoded)
        self.assertTrue(decode_event(bytes([0x30, 0, 9, 0])).decoded["on_wrist"])
        self.assertFalse(decode_event(bytes([0x30, 0, 8, 0])).decoded["charging"])

    def test_bond_conflict_does_not_override_gen5(self):
        self.assertEqual(decode_event(bytes([0x30, 0, 23, 0])).static_binary_label.label, "BLE Bonded")
        self.assertEqual(decode_event(bytes([0x30, 0, 23, 0])).name, "EVENT_23")
        self.assertEqual(decode_event(bytes([0x30, 0, 31, 0])).name, "BLE_BONDED")

    def test_event_and_command_namespaces_are_separate(self):
        self.assertEqual(event_label(106).label, "IMU Cal Data")
        self.assertEqual(command_label(106).label, "Set RT IMU")
        self.assertIsNone(decode_event(bytes([0x30, 0, 9, 1])).static_binary_label)

    def test_bridge_distinguishes_pack_attachment_and_charging(self):
        from whoop.windows_bridge import decode_hardware_event_inner
        for eid, attached in ((21, True), (22, False)):
            result = decode_hardware_event_inner(bytes([0x30, 0, eid, 0]))
            self.assertEqual(result["pack_connected"], attached)
            self.assertNotIn("charging", result)
        for eid, charging in ((7, True), (8, False)):
            result = decode_hardware_event_inner(bytes([0x30, 0, eid, 0]))
            self.assertEqual(result["charging"], charging)
        result = decode_hardware_event_inner(bytes([0x30, 0, 23, 0]))
        self.assertEqual(result["name"], "EVENT_23")
        self.assertEqual(result["static_binary_label"], "BLE Bonded")
        self.assertFalse(result["static_binary_label_wire_verified"])
        self.assertEqual(decode_hardware_event_inner(bytes([0x30, 0, 31, 0]))["name"], "BLE_BONDED")
