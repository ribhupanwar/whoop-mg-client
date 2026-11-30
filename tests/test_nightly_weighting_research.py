import unittest
from whoop.nightly_weighting_research import Epoch,Night,estimate,benchmark

def night(start=0, ref=50):
    return Night(start,start+120,tuple(Epoch(start+i*30,60-i*2,20+i*10,i/3,0,True)
          for i in range(4)),ref,55,35,57)

class NightlyWeightingTests(unittest.TestCase):
    def test_weights(self):
        n=night()
        self.assertEqual(estimate(n,"hrv"),(35,1))
        self.assertGreater(estimate(n,"hrv",1,1)[0],35)
        self.assertLess(estimate(n,"rhr",1,1)[0],57)
    def test_missing_quality(self):
        n=Night(0,120,(Epoch(0,60,40,.8,0,True),Epoch(30,60,40,.0,1,True)),40,60,40,60)
        self.assertEqual(estimate(n,"hrv"),(None,.25))
    def test_duplicate(self):
        e=Epoch(0,60,40,.8,0,True)
        with self.assertRaises(ValueError):
            estimate(Night(0,120,(e,e),40,60,40,60),"hrv")
    def test_held_out_reference_does_not_select_weights(self):
        train=[night(i*1000) for i in range(3)]
        a=benchmark(train+[night(3000,50)],1,"hrv")
        b=benchmark(train+[night(3000,20)],1,"hrv")
        self.assertEqual(a["weights"],b["weights"])
        self.assertEqual(a["test_matched"],1)
