import struct
import unittest
from unittest.mock import patch

from tools import firmware_sensor_reference_probe as probe


class FirmwareSensorProbeTests(unittest.TestCase):
    def test_coefficient_table_preserves_raw_float_bits(self):
        data = bytearray(probe.COEFF_OFFSET + 96)
        words = (0x375A1A93, 0x38F59395, 0x3827C5AC, 0x3F800000)
        struct.pack_into('<4I', data, probe.COEFF_OFFSET + 16, *words)
        struct.pack_into('<I', data, probe.COEFF_OFFSET, 0x7FC00000)
        rows = probe.coefficient_rows(data)
        self.assertEqual(len(rows), 6)
        self.assertEqual(rows[1]['words'], [f'{w:08x}' for w in words])
        self.assertEqual(rows[1]['values'][-1], 1.0)
        self.assertEqual(rows[0]['words'][0], '7fc00000')
        self.assertIsNone(rows[0]['values'][0])
        with self.assertRaises(ValueError):
            probe.coefficient_rows(data[:-1])

    def test_known_thumb_encodings_and_offset_filter(self):
        data = bytes.fromhex('85f8490495f94a24d5f84c04 85f84704 8df84904 9ff84904')
        result = probe.scan_candidates(data)
        self.assertEqual([(r['op'], r['displacement'], r['base_register'], r['value_register'])
                          for r in result['memory_candidates']],
                         [('strb', '0x449', 5, 0), ('ldrsb', '0x44a', 5, 2),
                          ('ldr', '0x44c', 5, 0)])

    def test_literal_loads_and_pointer_candidates(self):
        raw = bytearray(32)
        # 16-bit positive literal load at 0 -> literal at 16.
        struct.pack_into('<H', raw, 0, 0x4803)
        # Wide positive load at 4 -> literal at 20.
        struct.pack_into('<HH', raw, 4, 0xF8DF, 0x000C)
        # Wide negative load at 24 -> literal at 16.
        struct.pack_into('<HH', raw, 24, 0xF85F, 0x100C)
        struct.pack_into('<II', raw, 16, 0x10091CE0, 0x154330)
        result = probe.scan_candidates(raw)
        self.assertEqual([x['literal_offset'] for x in result['literal_load_candidates']],
                         ['0x10', '0x14', '0x10'])
        self.assertEqual(result['counts']['pointer'], 2)

    def test_bounded_candidates_and_exact_total(self):
        data = bytes.fromhex('85f84904') * 300
        result = probe.scan_candidates(data)
        self.assertEqual(result['counts']['memory'], 300)
        self.assertTrue(result['truncated']['memory'])
        self.assertEqual(len(result['memory_candidates']), probe.LIMIT)

    def test_unverified_image_rejected_before_scan(self):
        with patch.object(probe, 'scan_candidates') as scan:
            with self.assertRaises(ValueError):
                probe.build_report(b'not the pinned image')
            scan.assert_not_called()
        with patch.object(probe, 'SIZE', 4):
            with self.assertRaises(ValueError):
                probe.validate_image(b'abcd')


if __name__ == '__main__':
    unittest.main()
