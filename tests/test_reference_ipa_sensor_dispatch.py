from collections import Counter
import unittest

from whoop.reference_ipa_sensor_dispatch import (
    IPA_SHA, REGISTRY, FAMILIES, TABLES, IMU_OFFSETS, IMU_SIZES,
    verify_tables, extract_registry, count_reference_sensor_dispatch,
    sensor_dispatch_metadata,
)


def table_report():
    return f'program_sha256={IPA_SHA}\n' + ''.join(
        f'{address:x} hex={data.hex()}\n' for address, data in TABLES.items())


class SensorDispatchTests(unittest.TestCase):
    def test_exact_registry_and_routes(self):
        self.assertEqual(set(FAMILIES), {10, 11, 16, 17, 20, 21})
        self.assertEqual(len(REGISTRY), 12)
        for rev, pair in FAMILIES.items():
            self.assertEqual(REGISTRY[0x2B00 | rev], pair[:2])
            self.assertEqual(REGISTRY[0x2F00 | rev], pair[:2])

    def test_all_route_revision_pairs(self):
        c = Counter()
        for route in range(256):
            for rev in range(256):
                count_reference_sensor_dispatch(bytes((route, rev)), c)
        for short in (b'', b'\x2b', b'\x2f'):
            count_reference_sensor_dispatch(short, c)
        self.assertEqual(c['ipa_sensor_dispatch_observations'], 512)
        self.assertEqual(c['ipa_sensor_dispatch_local_registry_match'], 12)
        self.assertEqual(c['ipa_sensor_dispatch_not_in_this_registry'], 500)
        for rev in (18, 19, 22, 24, 25, 26, 28):
            self.assertEqual(c[f'ipa_sensor_dispatch_r{rev}_not_in_this_registry'], 2)

    def test_fixed_header_offsets(self):
        self.assertEqual(IMU_OFFSETS[:13], (0, 1, 2, 3, 4, 10, 14, 16, 17, 18, 20, 22, 24))
        self.assertEqual(IMU_SIZES[:12], (1, 1, 1, 1, 6, 4, 2, 1, 1, 2, 2, 2))
        self.assertEqual(sum(IMU_SIZES[:12]), 24)
        for i in range(12):
            self.assertEqual(IMU_OFFSETS[i] + IMU_SIZES[i], IMU_OFFSETS[i + 1])

    def test_table_verifier_requires_every_byte(self):
        report = table_report()
        verify_tables(report)
        for address, data in TABLES.items():
            old = f'{address:x} hex={data.hex()}'
            for bad in (data[:-1], bytes([data[0] ^ 1]) + data[1:]):
                with self.assertRaises(ValueError):
                    verify_tables(report.replace(old, f'{address:x} hex={bad.hex()}'))
        with self.assertRaises(ValueError):
            verify_tables(report + '1098e0678 hex=ff\n')
        with self.assertRaises(ValueError):
            verify_tables(report.replace(IPA_SHA, 'bad'))

    def test_registry_rejects_missing_or_wrong_hash(self):
        for report in ('', f'program_sha256={IPA_SHA}\n', 'program_sha256=bad\n'):
            with self.assertRaises(ValueError):
                extract_registry(report)

    def test_no_admission_or_absence_claim(self):
        m = sensor_dispatch_metadata()
        self.assertTrue(m['imu_fixed_header_reader_writer_agree'])
        self.assertTrue(m['comparison_only'])
        for key in ('complete_ipa_decoder_census', 'physical_layout_verified',
                    'absence_of_device_emission_proven'):
            self.assertFalse(m[key])
