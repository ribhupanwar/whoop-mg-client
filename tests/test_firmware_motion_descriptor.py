import unittest
from whoop.accuracy.firmware_motion_descriptor import DescriptorReference, QUANTIZED_MODEL_SHAPE


class DescriptorReferenceTests(unittest.TestCase):
    def test_two_contiguous_blocks(self):
        r = DescriptorReference()
        self.assertEqual(QUANTIZED_MODEL_SHAPE, (45, 15, 10, 10, 1))
        first = r.append(list(range(100)))
        self.assertEqual(len(first), 12)
        self.assertEqual((r.pending_count, r.pending_sum), (4, 390))
        second = r.append(list(range(100, 200)))
        self.assertEqual(first + second, [i + 3.5 for i in range(0, 200, 8)])
        self.assertEqual((r.pending_count, r.pending_sum), (0, 0))

    def test_invalid_block_is_atomic_and_explicit_reset(self):
        r = DescriptorReference()
        r.append([2.0] * 100)
        self.assertIsNone(r.append([1.0] * 99))
        self.assertIsNone(r.append([1.0] * 99 + [float('nan')]))
        self.assertIsNone(r.append([3.4e38] * 100))
        self.assertEqual((r.pending_count, r.pending_sum), (4, 8))
        r.reset()
        self.assertEqual(r.append([6.0] * 100), [6.0] * 12)


if __name__ == '__main__':
    unittest.main()
