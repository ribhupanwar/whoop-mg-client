import math
import struct
import unittest
from .motion_fusion_reference_v30 import FusionReference, qualified_segments, replay_blocks


def modes():
    return [('madgwick',dict(beta=0.05)),('mahony',dict(kp=1.,ki=0.05))]


def block(i, *, gyro=100, rail=False):
    b = bytearray(1232)
    b[:2] = b'\x2b\x15'
    struct.pack_into('<IIH',b,3,i,1000+i,123)
    b[13:20] = bytes.fromhex('04640064000300')
    struct.pack_into('<HHBB',b,620,100,gyro,5,2)
    struct.pack_into('<100h',b,420,*([4096]*100))
    if rail:
        struct.pack_into('<h',b,632,-32768)
    return bytes(b)


class Tests(unittest.TestCase):
    def test_stationary_six_poses(self):
        for mode,gains in modes():
            for axis in range(3):
                for sign in (-1,1):
                    a = tuple(sign if i==axis else 0 for i in range(3))
                    f = FusionReference(mode,(1,2,3),**gains)
                    for i in range(100):
                        out = f.consume(i,a,(0,0,0))
                        if out is not None:
                            self.assertTrue(all(abs(v)<1e-12 for v in out[0]))
                            self.assertEqual(len(out[1]),11)
                            self.assertAlmostEqual(math.hypot(*out[1][6:9]),1.)

    def test_rotation_tracking(self):
        for mode,gains in modes():
            f = FusionReference(mode,(1,2,3),**gains)
            for i in range(101):
                theta = math.pi*i/200
                f.consume(i,(0,math.sin(theta),math.cos(theta)),(90,0,0))
            self.assertAlmostEqual(abs(f.q[0]),math.sqrt(0.5),delta=0.005)
            self.assertAlmostEqual(abs(f.q[1]),math.sqrt(0.5),delta=0.005)
            self.assertAlmostEqual(math.hypot(*f.q),1.)

    def test_gravity_correction(self):
        for mode,gains in modes():
            f = FusionReference(mode,(1,2,3),**gains)
            f.consume(0,(0,0,1),(0,0,0))
            f.q = (math.cos(0.1),math.sin(0.1),0.,0.)
            for i in range(1,501):
                f.consume(i,(0,0,1),(0,0,0))
            self.assertLess(abs(f.q[1]),0.01)

    def test_axis_map_and_rejection(self):
        f = FusionReference('madgwick',(2,-1,3),beta=.05)
        row = f.consume(0,(0,1,0),(0,180,0))
        self.assertAlmostEqual(row[0][3],math.pi)
        for axes in ((1,1,3),(-1,2,3),(0,2,3)):
            with self.assertRaises(ValueError): FusionReference('madgwick',axes,beta=.05)

    def test_segment_reset(self):
        for mode,gains in modes():
            f = FusionReference(mode,(1,2,3),**gains)
            f.consume(0,(0,0,1),(0,0,0))
            with self.assertRaises(ValueError): f.consume(2,(0,0,1),(0,0,0))
            f.reset()
            self.assertIsNotNone(f.consume(2,(0,0,-1),(0,0,0)))
            self.assertEqual(f.corrections,0)

    def test_accel_gate(self):
        for mode,gains in modes():
            f = FusionReference(mode,(1,2,3),**gains)
            with self.assertRaises(ValueError): f.consume(0,(0,0,2),(0,0,0))
            f.consume(0,(0,0,1),(0,0,0))
            f.consume(1,(0,0,2),(0,0,0))
            self.assertEqual(f.corrections,0)

    def test_block_continuity_and_counts(self):
        b = [block(0,gyro=0),block(1),block(2),block(4),block(5,rail=True),block(6)]
        self.assertEqual([len(s) for s in qualified_segments(b)],[2,1,1])
        for mode,gains in modes():
            r = replay_blocks(b,mode,(1,2,3),**gains)
            self.assertEqual((r['input_vectors'],r['output_rows'],r['scalar_features']),(400,200,4000))
            self.assertEqual(r['nominal_100_row_windows'],1)
            self.assertEqual(r['nominal_300_row_windows'],0)

    def test_bad_values_and_mode(self):
        f = FusionReference('mahony',(1,2,3),kp=1.,ki=.05)
        with self.assertRaises(ValueError): f.consume(0,(0,float('nan'),1),(0,0,0))
        with self.assertRaises(ValueError): FusionReference('unknown',(1,2,3),beta=.05)
        with self.assertRaises(ValueError): FusionReference('madgwick',(1,2,3),beta=-.1)
        with self.assertRaises(ValueError): list(qualified_segments([b'bad']))


if __name__ == '__main__': unittest.main()
