import unittest
from tools.benchmark_activity_mhealth_stream import Episode, WIDTH, episodes, fixed_stream, score


def windows(*labels):
    return [(i*WIDTH, (i+1)*WIDTH, y if y != 'invalid' else None, y != 'invalid')
            for i,y in enumerate(labels)]


class StreamTests(unittest.TestCase):
    def test_clock_independent_of_label_and_invalid_sensor(self):
        def row(label, invalid=False):
            p = ['1']*24
            p[14] = 'nan' if invalid else '9.80665'
            p[23] = str(label)
            return ' '.join(p)
        rows = [row(0)]*250 + [row(4)]*250 + [row(4, True)] + [row(9)]*499 + [row(0)]
        parsed, truth = fixed_stream(rows, lambda axes: (axes[0][0],))
        self.assertEqual(parsed, [(0,500,(1.0,)),(500,1000,None)])
        self.assertEqual(truth[-1], Episode('unlabelled',1000,1001))
        # The label is not consumed by inference, even if unknown.
        relabelled = [r.rsplit(' ',1)[0]+' 999' for r in rows]
        self.assertEqual(fixed_stream(relabelled,lambda a:(a[0][0],))[0],parsed)

    def test_bridge_only_bounded_abstention(self):
        self.assertEqual(episodes(windows('running',None,'running',None)),
                         [Episode('running',0,1500)])
        for gap in [('rest',), ('cycling',), ('invalid',), (None,None)]:
            self.assertEqual(episodes(windows('running',*gap,'running')),[])

    def test_missing_windows_never_bridge(self):
        self.assertEqual(episodes([(0,500,'running',True),(1000,1500,'running',True)]),[])
        with self.assertRaises(ValueError):
            episodes([(0,500,'running',True),(0,500,'running',True)])

    def test_match_and_unlabelled_exposure(self):
        truth = [Episode('unlabelled',0,500),Episode('running',500,1500),Episode('rest',1500,2000)]
        result = score([Episode('running',0,1000),Episode('running',1000,2000)],truth)
        self.assertEqual(result['matched'],0)  # each IoU 1/3
        result = score([Episode('running',0,1500)],truth)
        self.assertEqual(result['matched'],1)
        self.assertEqual(result['exposure_s']['unlabelled'],10)
        self.assertEqual(result['exposure_s']['correct'],20)
        self.assertEqual(result['onset']['mean_signed_s'],-10)
        self.assertEqual(score([],truth)['onset'],None)

    def test_one_to_one_match(self):
        result = score([Episode('running',0,500),Episode('running',500,1000)],
                       [Episode('running',0,1000)])
        self.assertEqual(result['matched'],1)


if __name__ == '__main__':
    unittest.main()
