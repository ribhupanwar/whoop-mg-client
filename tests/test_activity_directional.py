import math
import struct
import unittest
from whoop.accuracy.activity_directional import features


class DirectionalTests(unittest.TestCase):
    def test_constant_magnitude_rotation(self):
        for hz in (20,25,50,100):
            n = hz*10
            zero = [0.0]*n
            x = [math.cos(2*math.pi*i/hz) for i in range(n)]
            y = [math.sin(2*math.pi*i/hz) for i in range(n)]
            static = features([[1.0]*n]+[zero]*5,hz)
            moving = features([x,y,zero,zero,zero,zero],hz)
            self.assertAlmostEqual(static[0],moving[0])
            self.assertEqual(static[1:8],(0.0,)*7)
            self.assertAlmostEqual(moving[1],math.log(2))
            self.assertAlmostEqual(moving[3],1)
            self.assertAlmostEqual(moving[5],-(n-int(.5*hz+.5))/n,delta=.02)
            self.assertAlmostEqual(moving[6],.9)
            self.assertAlmostEqual(moving[7],.8)
            self.assertEqual(moving[8:],(0.0,)*8)

    def test_rotation_invariance(self):
        n=500
        x=[math.cos(i/10) for i in range(n)]
        y=[math.sin(i/8) for i in range(n)]
        z=[.3]*n
        angle=.73
        a=[math.cos(angle)*u-math.sin(angle)*v for u,v in zip(x,y)]
        b=[math.sin(angle)*u+math.cos(angle)*v for u,v in zip(x,y)]
        for p,q in zip(features([x,y,z,x,y,z],50),features([a,b,z,a,b,z],50)):
            self.assertAlmostEqual(p,q,places=12)

    def test_invalid_inputs(self):
        self.assertIsNone(features([[0.0]*500]*6,49))
        self.assertIsNone(features([[0.0]*500]*6,50.0))
        self.assertIsNone(features([[1e308,-1e308]*250]*6,50))
        self.assertIsNone(features([[0.0]*499]*6,50))
        self.assertIsNone(features([[0.0]*500]*5,50))
        self.assertIsNone(features([[0.0]*500]*5+[[math.nan]*500],50))

    def test_r21_gate(self):
        def block(i):
            b=bytearray(1232)
            b[:2]=bytes((47,21))
            struct.pack_into('<IIH',b,3,i*3,1000+i,0)
            b[13:20]=bytes((4,100,0,100,0,3,0))
            struct.pack_into('<HH',b,620,100,100)
            struct.pack_into('<100h',b,20,*([4096]*100))
            return b
        from whoop.accuracy.activity_directional import qualified_r21_features
        blocks=[block(i) for i in range(10)]
        self.assertEqual(qualified_r21_features(blocks),features([[1.0]*1000]+[[0.0]*1000]*5,100))
        self.assertIsNone(qualified_r21_features(blocks[:-1]+[block(11)]))
        self.assertIsNone(qualified_r21_features(blocks[:-1]+[block(8)]))
        blocks[-1][625]=1
        self.assertIsNone(qualified_r21_features(blocks))
