import math
import unittest
from motion_preprocess_reference_v29 import (
    FixedRateReference, orientation_from_quaternion, unwrap_degrees,
)


class Checks(unittest.TestCase):
    def test_stationary_orientation(self):
        g,a,r = orientation_from_quaternion((2,0,0,0),(0,0,1))
        self.assertEqual(g,(0,0,1))
        self.assertEqual(a,(0,0,0))
        self.assertEqual(r,(0,0,0))

    def test_quaternion_roll_and_sign(self):
        q = (math.sqrt(0.5), math.sqrt(0.5), 0, 0)
        g,a,r = orientation_from_quaternion(q,(0,1,0))
        for actual, expected in zip(g,(0,1,0)):
            self.assertAlmostEqual(actual,expected)
        self.assertTrue(all(abs(v)<1e-12 for v in a))
        self.assertAlmostEqual(r[0],math.pi/2)
        self.assertEqual((g,a,r),orientation_from_quaternion(tuple(-v for v in q),(0,1,0)))

    def test_unwrap(self):
        self.assertEqual(unwrap_degrees(179,-179),181)
        self.assertEqual(unwrap_degrees(-179,179),-181)
        self.assertEqual(unwrap_degrees(539,-179),541)

    def test_count_and_dc(self):
        f = FixedRateReference(3)
        out = [v for _ in range(2900) if (v:=f.consume((2,-3,1))) is not None]
        self.assertEqual(len(out),1450)
        self.assertTrue(all(abs(v-e)<1e-12 for row in out for v,e in zip(row,(2,-3,1))))

    def test_passband_alias_and_reset(self):
        def rms_at(freq):
            f = FixedRateReference(1)
            out = [v[0] for i in range(1000) if (v:=f.consume((math.sin(2*math.pi*freq*i/100),))) is not None][100:]
            return math.sqrt(sum(v*v for v in out)/len(out))
        self.assertGreater(rms_at(5),0.70)
        self.assertLess(rms_at(35),0.02)
        f = FixedRateReference(1)
        for _ in range(19): f.consume((1,))
        f.reset()
        self.assertAlmostEqual(f.consume((10,))[0],10)

    def test_native_50hz_and_validation(self):
        f = FixedRateReference(2,50)
        self.assertEqual(f.consume((1,2)),(1,2))
        self.assertEqual(f.consume((3,4)),(3,4))
        for values in ((1,), (1,float('nan'))):
            with self.assertRaises(ValueError): f.consume(values)
        with self.assertRaises(ValueError): FixedRateReference(1,200)
        with self.assertRaises(ValueError): orientation_from_quaternion((0,0,0,0),(0,0,1))
        with self.assertRaises(ValueError): unwrap_degrees(float('inf'),0)


if __name__ == '__main__':
    unittest.main()
