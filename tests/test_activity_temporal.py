import importlib.util
import math
import unittest


@unittest.skipUnless(importlib.util.find_spec('torch'), 'optional PyTorch research dependency')
class TemporalTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        import torch
        torch.set_num_threads(1)

    def test_resample_and_invalid(self):
        from whoop.accuracy.activity_temporal import resample
        rows=[(float(i),)*6 for i in range(250)]
        self.assertEqual(resample(rows,50,5)[0],(.5,)*6)
        with self.assertRaises(ValueError): resample(rows[:-1],50,5)
        rows[0]=(math.nan,)*6
        with self.assertRaises(ValueError): resample(rows,50,5)

    def test_causal_encoding(self):
        import torch
        from whoop.accuracy.activity_temporal import TemporalNet
        model=TemporalNet(2)
        x=torch.randn(1,6,125); changed=x.clone(); changed[:,:,60:]+=99
        self.assertTrue(torch.equal(model.encode(x)[:,:,:60],model.encode(changed)[:,:,:60]))
        self.assertEqual(model(x)[0].shape,(1,2))

    def test_disjoint_training_and_calibration(self):
        from whoop.accuracy.activity_temporal import evaluate
        def rows(subject):
            return [(subject,y,tuple((v,)*6 for _ in range(125)))
                    for y,v in [('a',-2.),('b',2.)] for _ in range(4)]
        train,cal,test=map(rows,(1,2,3))
        result=evaluate(train,cal,test,seconds=5,epochs=20)
        self.assertEqual((result['known'],result['correct'],result['accepted']),(8,8,8))
        self.assertEqual(result,evaluate(train,cal,test,seconds=5,epochs=20))
        self.assertEqual(evaluate(train,cal[:1],test,seconds=5,epochs=20)['accepted'],0)
        with self.assertRaises(ValueError): evaluate(train,cal,cal,seconds=5)

    def test_dataset_boundaries(self):
        from tools.benchmark_activity_temporal import mhealth_windows,dsads_segment
        def line(label): return ' '.join(['1']*23+[str(label)])
        self.assertEqual(len(list(mhealth_windows([line(4)]*499+[line(0)]+[line(4)]*499))),0)
        self.assertEqual(len(list(mhealth_windows([line(4)]*500))),1)
        self.assertEqual(len(dsads_segment([','.join(['1']*45)]*125)),125)
        with self.assertRaises(ValueError): dsads_segment([','.join(['1']*45)]*250)
