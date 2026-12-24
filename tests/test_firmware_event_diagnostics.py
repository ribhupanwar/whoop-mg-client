"""Diagnostic event decoder, HELLO rev 3, and deterministic framing fuzz tests.

Provenance:
- Events 61, 62, 63, 110, 112, 117, 120 layouts cross-checked against public
  OpenHoop MG (firmware 50.43.2.0) console-matched specifications.
- Event 63 ambient vs battery-cell temperature labeling is owner-supplied only,
  so keys stay neutral (temp_a_c / temp_b_c).
- Event 124 (RAW_SESSION_STATE) 12-byte payload confirmed in local MG captures
  but intentionally kept opaque (no speculative field meanings).
"""

from __future__ import annotations

import random
import struct
import unittest

from whoop.constants import HardwareEvent, PacketType
from whoop.framing import GEN4_PROFILE, GEN5_PROFILE, build_frame, parse_frame
from whoop.packets import EVENT_NAMES, decode_event, decode_gen5_hello_body


def _event_frame(eid: int, body: bytes, unix: int = 1_795_000_000, subsec: int = 16384) -> bytes:
    header = struct.pack("<BBH IHH", PacketType.EVENT, 1, eid, unix, subsec, len(body))
    return header + body


class TestFirmwareEventDiagnostics(unittest.TestCase):
    def test_event_names_and_enum_values(self) -> None:
        expected = {
            HardwareEvent.BOOT_DEVICE_INFO: (61, "BOOT_DEVICE_INFO"),
            HardwareEvent.BOOT_COUNTER: (62, "BOOT_COUNTER"),
            HardwareEvent.EXTENDED_BATTERY_INFORMATION: (63, "EXTENDED_BATTERY_INFORMATION"),
            HardwareEvent.CHARGER_STATUS_REPORT: (110, "CHARGER_STATUS_REPORT"),
            HardwareEvent.REBOOT_REASON: (112, "REBOOT_REASON"),
            HardwareEvent.CHARGER_STATUS_CHANGED: (117, "CHARGER_STATUS_CHANGED"),
            HardwareEvent.WEAR_DETECT_STATE: (120, "WEAR_DETECT_STATE"),
            HardwareEvent.RAW_SESSION_STATE: (124, "RAW_SESSION_STATE"),
        }
        for member, (eid, name) in expected.items():
            self.assertEqual(int(member), eid)
            self.assertEqual(EVENT_NAMES[eid], name)

    def test_event_61_boot_device_info_omits_identity(self) -> None:
        body = bytearray(40)
        body[0] = 2
        body[1:11] = b"SECRET1234"
        body[26:30] = bytes([50, 43, 2, 0])
        body[33:36] = bytes([12, 0, 6])
        ev = decode_event(_event_frame(61, bytes(body)))
        self.assertIsNotNone(ev)
        self.assertEqual(ev.decoded["fw_version"], "50.43.2.0")
        self.assertEqual(ev.decoded["sigproc_version"], "12.0.6")
        self.assertNotIn("serial", ev.decoded)
        self.assertNotIn("chip_id", ev.decoded)
        # Wrong length / revision rejected
        self.assertEqual(decode_event(_event_frame(61, bytes(39))).decoded, {})
        bad_rev = bytearray(body)
        bad_rev[0] = 1
        self.assertEqual(decode_event(_event_frame(61, bytes(bad_rev))).decoded, {})

    def test_event_62_boot_counter(self) -> None:
        body = bytearray(28)
        body[0] = 2
        struct.pack_into("<I", body, 20, 31)
        struct.pack_into("<I", body, 24, 817)  # unknown field must stay unlabelled
        ev = decode_event(_event_frame(62, bytes(body)))
        self.assertEqual(ev.decoded, {"boot_count": 31})

    def test_event_63_signed_fuel_gauge_currents_regression(self) -> None:
        # Negative discharge current (-1234 => -12.34 mA) and avg (-450 => -4.50 mA)
        body = struct.pack("<BhhHHHB", 3, -1234, -450, 295, 312, 415, 0)
        self.assertEqual(len(body), 12)
        ev = decode_event(_event_frame(63, body))
        self.assertEqual(ev.decoded["current_ma"], -12.34)
        self.assertEqual(ev.decoded["average_current_ma"], -4.5)
        self.assertEqual(ev.decoded["temp_a_c"], 29.5)
        self.assertEqual(ev.decoded["temp_b_c"], 31.2)
        self.assertEqual(ev.decoded["remaining_mah"], 41.5)
        # Backwards-compatible raw unsigned tuple preserved
        self.assertEqual(len(ev.decoded["extended_battery_words"]), 5)

    def test_event_110_112_117_diagnostics(self) -> None:
        b110 = bytes([1, 0, 1, 2, 0, 3, 0, 0])
        ev110 = decode_event(_event_frame(110, b110))
        self.assertEqual(ev110.decoded, {"charging": True, "charger_status": 2})

        b112 = bytearray(20)
        b112[0] = 1
        struct.pack_into("<H", b112, 12, 0x1001)
        ev112 = decode_event(_event_frame(112, bytes(b112)))
        self.assertEqual(ev112.decoded, {"pre_reboot_reason": 0x1001})

        ev117_on = decode_event(_event_frame(117, bytes([1, 2, 0, 0])))
        self.assertEqual(ev117_on.decoded, {"charger_status": 2, "charging": True})
        ev117_off = decode_event(_event_frame(117, bytes([1, 0, 0, 0])))
        self.assertEqual(ev117_off.decoded, {"charger_status": 0, "charging": False})

    def test_event_120_wear_detect_and_temp_clamp(self) -> None:
        body = bytearray(32)
        body[0] = 1
        body[1] = 3  # offWrist
        body[2] = 1  # onWristUnconfirmed
        body[3] = 7
        struct.pack_into("<H", body, 4, 0xFFFF)  # capped seconds
        body[6] = 16  # 2.0
        body[7] = 8  # 2.0
        body[8] = 32  # 2.0
        body[9] = 1
        body[10] = 10
        struct.pack_into("<f", body, 11, 1.25)
        body[16] = 4
        body[19] = 64  # 1.0
        body[20] = 32  # 0.5
        body[22] = 6
        body[23] = 120  # 60.0
        body[24] = 4  # 2.0
        body[25] = 64  # 0.5
        body[28] = 0  # clamped <= 10C -> None
        body[30] = 12
        ev = decode_event(_event_frame(120, bytes(body)))
        d = ev.decoded
        self.assertEqual(d["from_state"], "offWrist")
        self.assertEqual(d["to_state"], "onWristUnconfirmed")
        self.assertTrue(d["seconds_capped"])
        self.assertAlmostEqual(d["range_stability"], 1.25)
        self.assertAlmostEqual(d["accel_x"], 1.0)
        self.assertAlmostEqual(d["accel_y"], 0.5)
        self.assertAlmostEqual(d["hr_peak"], 60.0)
        self.assertAlmostEqual(d["harmonic_share"], 0.5)
        self.assertIsNone(d["skin_temp_c"])

        # Non-zero skin temp byte: 10 + 184 * 0.125 = 33.0 C
        body[28] = 184
        # State 4 must remain "unknown"
        body[2] = 4
        ev2 = decode_event(_event_frame(120, bytes(body)))
        self.assertEqual(ev2.decoded["skin_temp_c"], 33.0)
        self.assertEqual(ev2.decoded["to_state"], "unknown")

    def test_event_124_stays_strictly_opaque(self) -> None:
        raw_body = bytes.fromhex("01010103d90200000000003f")
        ev = decode_event(_event_frame(124, raw_body))
        self.assertIsNotNone(ev)
        self.assertEqual(ev.name, "RAW_SESSION_STATE")
        self.assertEqual(ev.decoded, {})
        self.assertEqual(ev.body, raw_body)

    def test_hello_revision_3_lock_and_cert_counter(self) -> None:
        body = bytearray(111)
        body[0] = 3
        struct.pack_into("<I", body, 1, 750)  # 75.0%
        body[91:94] = bytes([50, 43, 2])
        body[103] = 0x40  # data-locked
        struct.pack_into("<I", body, 107, 86400)
        locked = decode_gen5_hello_body(bytes(body))
        self.assertIsNotNone(locked)
        self.assertEqual(locked.hello_revision, 3)
        self.assertEqual(locked.lock_flags, 0x40)
        self.assertEqual(locked.cert_counter_s, 86400)
        self.assertTrue(locked.is_data_locked)
        self.assertFalse(locked.is_maverick)  # rev 1 invariant preserved

        body[103] = 0xC0  # uninitialized bit 0x80 overrides bit 0x40
        uninit = decode_gen5_hello_body(bytes(body))
        self.assertIsNone(uninit.is_data_locked)

        body[103] = 0x00
        unlocked = decode_gen5_hello_body(bytes(body))
        self.assertFalse(unlocked.is_data_locked)

        # Truncated rev 3 rejected
        self.assertIsNone(decode_gen5_hello_body(bytes(body[:110])))

    def test_deterministic_seeded_malformed_frame_and_event_fuzz(self) -> None:
        rng = random.Random(20261223)
        for _ in range(1000):
            n = rng.randint(0, 140)
            blob = bytes(rng.getrandbits(8) for _ in range(n))
            # Must never raise on arbitrary bytes
            _ = parse_frame(blob, GEN5_PROFILE)
            _ = parse_frame(blob, GEN4_PROFILE)
            _ = decode_event(blob)
            _ = decode_gen5_hello_body(blob)

        # Round-trip valid Gen5 frames and verify single-bit corruption rejection
        for _ in range(100):
            inner_len = rng.randint(1, 128)
            inner = bytes(rng.getrandbits(8) for _ in range(inner_len))
            frame = build_frame(inner, GEN5_PROFILE)
            parsed = parse_frame(frame, GEN5_PROFILE)
            self.assertIsNotNone(parsed)
            self.assertTrue(parsed.startswith(inner))
            # Flip one random bit anywhere in the frame -> must reject
            bit_idx = rng.randint(0, len(frame) - 1)
            corrupted = bytearray(frame)
            corrupted[bit_idx] ^= 1 << rng.randint(0, 7)
            self.assertIsNone(parse_frame(bytes(corrupted), GEN5_PROFILE))


if __name__ == "__main__":
    unittest.main()
