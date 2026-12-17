from collections import Counter
import struct
import unittest

from whoop.reference_ipa_imu_layout import (
    HEADER, TYPE_NAMES, inspect_imu_writer_candidate,
    count_reference_imu_shape, ipa_imu_layout_metadata,
)


def make_packet(a=2, g=1, packet_type=51):
    body = HEADER.pack(packet_type, 7, 0x80, 0xAA, 0x12345678,
                       0x1234, 0x23456789, 0xABCD, 4, 5, 100, a, g)
    words = tuple((0x8000 + i) & 0xFFFF for i in range(3 * (a + g)))
    body += struct.pack(f'<{len(words)}H', *words)
    return body + b'\xA5' * (-len(body) % 4)


class ReferenceIPAIMULayoutTests(unittest.TestCase):
    def test_header_exact_candidate_and_axis_order(self):
        self.assertEqual(HEADER.size, 24)
        p = inspect_imu_writer_candidate(make_packet())
        self.assertEqual((p.packet_type, p.revision_raw, p.flags_raw, p.reserved_raw),
                         (51, 7, 0x80, 0xAA))
        self.assertEqual((p.epoch_word_raw, p.epoch_fraction_raw), (0x12345678, 0x1234))
        self.assertEqual((p.metric_sequence_raw, p.sub_sequence_raw), (0x23456789, 0xABCD))
        self.assertEqual((p.accel_range_raw, p.gyro_range_raw, p.sample_rate_raw), (4, 5, 100))
        self.assertEqual((p.accel_count, p.gyro_count), (2, 1))
        self.assertEqual(p.axes_raw, ((32768, 32769), (32770, 32771),
                                      (32772, 32773), (32774,), (32775,), (32776,)))
        self.assertEqual(p.padding_raw, b'\xA5\xA5')

    def test_asymmetric_and_zero_counts(self):
        for a, g in ((0, 0), (0, 4), (5, 0), (1, 3), (100, 99)):
            p = inspect_imu_writer_candidate(make_packet(a, g, 52))
            self.assertEqual(tuple(map(len, p.axes_raw)), (a, a, a, g, g, g))
            self.assertEqual(p.packet_type, 52)

    def test_reject_truncation_oversize_and_other_routes(self):
        good = make_packet()
        for bad in (b'', good[:23], good[:-4], good + b'\0'*4,
                    b'\x2f'+good[1:], b'\x33'+b'\0'*65523):
            self.assertIsNone(inspect_imu_writer_candidate(bad))
        corrupt = bytearray(good)
        struct.pack_into('<HH', corrupt, 20, 65535, 65535)
        self.assertIsNone(inspect_imu_writer_candidate(bytes(corrupt)))

    def test_competing_shapes_are_not_decoder_admission(self):
        c = Counter()
        count_reference_imu_shape(make_packet(), c)
        older = bytearray(32)
        older[0] = 52
        struct.pack_into('<HH', older, 16, 2, 0)
        count_reference_imu_shape(bytes(older), c)
        struct.pack_into('<HH', older, 20, 1, 0)
        count_reference_imu_shape(bytes(older), c)
        count_reference_imu_shape(b'\x33', c)
        count_reference_imu_shape(b'\x2f\x33', c)
        self.assertEqual(c['ipa_imu_type_observations'], 4)
        for result in ('writer_only', 'older_only', 'both', 'neither'):
            self.assertEqual(c[f'ipa_imu_shape_{result}'], 1)

    def test_metadata_limits_and_exact_type_names(self):
        self.assertEqual(len(TYPE_NAMES), 17)
        self.assertEqual(TYPE_NAMES[51], 'IMUPacket')
        self.assertEqual(TYPE_NAMES[52], 'IMUPacket')
        self.assertEqual(TYPE_NAMES[41], 'RealtimeStepsPacket')
        self.assertEqual(TYPE_NAMES[43], 'StrapSensorDataEnvelopePacket')
        m = ipa_imu_layout_metadata()
        self.assertTrue(m['comparison_only'])
        self.assertTrue(m['reader_tables_verified'])
        self.assertTrue(m['reader_writer_fixed_header_agreement'])
        for key in ('physical_layout_verified',
                    'signedness_and_scale_verified', 'timestamp_units_verified',
                    'production_admission_changed'):
            self.assertFalse(m[key])
