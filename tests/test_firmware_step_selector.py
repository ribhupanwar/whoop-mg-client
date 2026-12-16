import struct
import unittest
from whoop.accuracy.firmware_step_selector import MODEL_SHAPE, select, read_verified_inner


class FirmwareStepSelectorTests(unittest.TestCase):
    def test_shape_and_smoothed_selection(self):
        self.assertEqual(MODEL_SHAPE, (51, 32, 32, 1))
        result = select(100, 4, 2, 0.5, raw_score=0)
        self.assertAlmostEqual(result.smoothed_score, 0.35)
        self.assertTrue(result.first_branch)
        self.assertEqual(result.counter, 104)

    def test_hold_threshold_and_wrap(self):
        result = select(65535, 4, 2, 0.8, held_score=0.24)
        self.assertFalse(result.first_branch)
        self.assertAlmostEqual(result.smoothed_score, 0.8)
        self.assertEqual(result.counter, 1)
        self.assertTrue(select(0, 1, 2, 0, held_score=0.241).first_branch)

    def test_invalid_inputs(self):
        for kwargs in ({}, {'raw_score': 0, 'held_score': 0}, {'raw_score': float('nan')}, {'raw_score': 2}):
            with self.assertRaises(ValueError):
                select(0, 1, 2, 0.5, **kwargs)
        with self.assertRaises(ValueError):
            select(-1, 1, 2, 0.5, raw_score=0)

    def test_wire_sources_preserve_contradictions(self):
        b = bytearray(112)
        b[:2] = b'\x2f\x12'
        struct.pack_into('<HHH', b, 49, 42, 120, 17)
        b[55:57] = bytes((255, 16))
        route = read_verified_inner(bytes(b))
        self.assertEqual((route.model_counter, route.context_counter), (42, 17))
        self.assertTrue(route.layout_matches)
        b[56] = 0
        route = read_verified_inner(bytes(b))
        self.assertIsNone(route.context_counter)
        self.assertFalse(route.layout_matches)
        b[53:55] = b'\x00\x00'
        route = read_verified_inner(bytes(b))
        self.assertEqual(route.context_counter, 42)
        self.assertIsNone(route.model_counter)
        self.assertTrue(route.layout_matches)
        b[52] = 1
        self.assertFalse(read_verified_inner(bytes(b)).layout_matches)
        b[56] = 0x11
        self.assertIsNone(read_verified_inner(bytes(b)).context_counter)
        self.assertIsNone(read_verified_inner(bytes(b[:-1])))
