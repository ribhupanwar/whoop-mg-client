import unittest
from whoop.accuracy.activity_repetitions import Repetition, RepetitionReference


class RepetitionTests(unittest.TestCase):
    def make(self):
        return RepetitionReference(low=-.5,high=.5,minimum=4,maximum=8)

    def test_two_cycles_and_no_double_count(self):
        c=self.make()
        events=[c.consume(i,v) for i,v in enumerate([-1,0,1,0,-1,-1,0,1,0,-1,-1])]
        self.assertEqual([e for e in events if e], [Repetition(0,2,4),Repetition(5,7,9)])

    def test_gap_invalid_and_boundary(self):
        for mode in ('gap','invalid','reset'):
            c=self.make(); c.consume(0,-1); c.consume(1,1)
            if mode=='gap': self.assertIsNone(c.consume(4,-1))
            elif mode=='invalid':
                c.consume(2,float('nan')); self.assertIsNone(c.consume(3,0)); self.assertIsNone(c.consume(4,-1))
            else:
                c.reset(); c.consume(2,0); c.consume(3,0); self.assertIsNone(c.consume(4,-1))

    def test_too_fast_slow_incomplete_and_order(self):
        c=self.make()
        self.assertTrue(all(c.consume(i,v) is None for i,v in enumerate([-1,1,-1]+[1]*9+[-1])))
        with self.assertRaises(ValueError): c.consume(12,-1)
        with self.assertRaises(ValueError): RepetitionReference(low=1,high=0,minimum=1,maximum=2)
