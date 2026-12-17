import struct
import unittest
from tools.research.verify_android_54830_revision_routes import short_array


def fixture(items, width=2):
    return (b'\x26\x00' + struct.pack('<i', 3) +
            struct.pack('<HHI', 0x300, width, len(items)) +
            struct.pack(f'<{len(items)}H', *items))


class RevisionArrayTests(unittest.TestCase):
    def test_ordered_values(self):
        self.assertEqual(short_array(fixture((19, 22)), 0), (19, 22))
        self.assertEqual(short_array(fixture((25, 26)), 0), (25, 26))

    def test_width_and_truncation(self):
        for blob in (fixture((19, 22), 1), fixture((19, 22))[:-1]):
            with self.assertRaises(ValueError):
                short_array(blob, 0)

    def test_out_of_bounds(self):
        with self.assertRaises(ValueError):
            short_array(b'\x26\x00' + struct.pack('<i', -1), 0)
