"""Regression tests for native write-gate parity and evidence provenance."""
import struct
import unittest
from types import SimpleNamespace

from tools.revision_gate_audit import GateAudit, gate


def frame(revision, *, packet=47, size=None, epoch=1763000000, subsec=0):
    sizes = {16: 1572, 17: 228, 18: 112, 20: 2128, 21: 1232, 22: 176, 24: 24, 26: 76}
    raw = bytearray(sizes.get(revision, 112) if size is None else size)
    raw[:2] = bytes((packet, revision))
    struct.pack_into('<IIH', raw, 3, 1, epoch, subsec)
    if revision == 21 and len(raw) == 1232:
        struct.pack_into('<H', raw, 16, 100)
    return raw


def observation(inner, *, crc_validated=True, crc_verified=True, synthetic=False,
                wire_direction="inbound"):
    return SimpleNamespace(inner=bytes(inner), crc_validated=crc_validated,
                           crc_verified=crc_verified, synthetic=synthetic, wire_direction=wire_direction)


class RevisionGateAuditTests(unittest.TestCase):
    def test_revision_allowlists_and_vendor_alias_shape(self):
        for revision in range(256):
            raw = frame(revision)
            if revision in (16, 17, 18, 20, 21, 22, 24, 26):
                self.assertIsNone(gate(raw), revision)
            else:
                self.assertEqual(gate(raw), f'unsupported_historical_revision_{revision}')
            raw[0] = 43
            if revision in (16, 17, 21):
                self.assertIsNone(gate(raw), revision)
            else:
                self.assertEqual(gate(raw), f'unsupported_live_revision_{revision}')
        self.assertIsNone(gate(frame(24, size=112)))
        self.assertEqual(gate(frame(24, size=76)), 'v24_bad_length_76')

    def test_header_validation_and_order(self):
        self.assertEqual(gate(b'\x2f\x0b'), 'invalid_length_2')
        self.assertEqual(gate(frame(28, size=4097)), 'invalid_length_4097')
        self.assertEqual(gate(frame(28, subsec=32768)), 'invalid_subsec_32768')
        self.assertEqual(gate(frame(16, packet=51)), 'unsupported_packet_type_0x33')
        for revision in (16, 17, 18, 20, 21, 22, 24, 26):
            prefix = 'r' if revision in (16, 17) else 'v'
            self.assertEqual(gate(frame(revision, epoch=0)), f'{prefix}{revision}_zero_timestamp')
        self.assertIsNone(gate(frame(26, subsec=32767)))

    def test_ecg_structure_and_live_control(self):
        r16 = frame(16)
        r16[1571] = 1
        self.assertEqual(gate(r16), 'r16_invalid_structure')
        r16[1571] = 0
        r16[1526] = 12
        self.assertEqual(gate(r16), 'r16_invalid_structure')
        r16[1526] = 11
        struct.pack_into('<H', r16, 24, 501)
        self.assertEqual(gate(r16), 'r16_invalid_structure')
        struct.pack_into('<H', r16, 24, 500)
        self.assertIsNone(gate(r16))
        r17 = frame(17, packet=43, epoch=0)
        self.assertEqual(gate(r17), 'r17_control_or_zero_timestamp')
        struct.pack_into('<H', r17, 24, 100)
        self.assertIsNone(gate(r17))
        struct.pack_into('<H', r17, 24, 101)
        self.assertEqual(gate(r17), 'r17_invalid_structure')
        self.assertEqual(gate(frame(17, size=224)), 'r17_invalid_structure')

    def test_optical_and_imu_counts(self):
        for i in range(5):
            r20 = frame(20)
            r20[18 + 422 * i] = 50
            self.assertIsNone(gate(r20))
            r20[18 + 422 * i] = 51
            self.assertEqual(gate(r20), 'v20_invalid_structure')
        r21 = frame(21, packet=43)
        struct.pack_into('<H', r21, 16, 101)
        self.assertEqual(gate(r21), 'v21_accel_count_gt_100_101')
        struct.pack_into('<H', r21, 16, 0)
        self.assertEqual(gate(r21), 'v21_both_counts_zero')
        struct.pack_into('<H', r21, 622, 101)
        self.assertEqual(gate(r21), 'v21_gyro_count_gt_100_101')
        struct.pack_into('<H', r21, 622, 99)
        self.assertIsNone(gate(r21))

    def test_noninbound_crc_does_not_become_acquisition_evidence(self):
        audit = GateAudit()
        for direction in ("inbound", "outbound", "unknown", None):
            audit.observe(observation(frame(28), wire_direction=direction))
            audit.observe(observation(frame(16, packet=43), wire_direction=direction))
        audit.observe(observation(frame(28), wire_direction="inbound", crc_verified=False))
        result = audit.summary(files=1, files_read=1)
        self.assertEqual(result['accepted'], {16: 1})
        self.assertEqual(result['rejected'], {28: 1})
        self.assertEqual(result['verified_wire_directions'],
                         {"inbound": 2, "outbound": 2, "unknown": 2, "unavailable": 2})
        self.assertEqual(result['excluded_revision_direction'], {
            rev: {"outbound": 1, "unknown": 1, "unavailable": 1} for rev in (16, 28)})
        self.assertEqual(result['excluded_revision_provenance'], {28: {'asserted_only': 1}})

    def test_crc_provenance_and_nonrevision_selectors(self):
        audit = GateAudit()
        for item in (observation(frame(11)), observation(frame(16, packet=43)),
                     observation(frame(24), crc_verified=False),
                     observation(frame(28), crc_validated=False),
                     observation(frame(22), synthetic=True),
                     observation(frame(18)), observation(frame(11, packet=51)),
                     observation(frame(21, subsec=65535)), observation(b'\x2f\x0c')):
            audit.observe(item)
        result = audit.summary(files=2, files_read=1)
        self.assertEqual(result['accepted'], {16: 1})
        self.assertEqual(result['rejected'], {11: 1, 21: 1, 12: 1})
        self.assertEqual(result['reasons'][12], {'invalid_length_2': 1})
        self.assertEqual(result['excluded_revision_provenance'],
                         {24: {'asserted_only': 1}, 28: {'crc_rejected': 1}, 22: {'synthetic': 1}})
        self.assertEqual(result['verified_v18_excluded'], 1)
        self.assertEqual(result['non_revision_transports'], {'0x33': 1})
        self.assertEqual(result['maxSubsec'][21], 65535)
        self.assertEqual(result['subsec_over'], {21: 1})
        self.assertEqual(result['files_unreadable'], 1)
        self.assertEqual(sum(result['frame_provenance'].values()), 9)


if __name__ == '__main__':
    unittest.main()
