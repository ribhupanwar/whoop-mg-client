import unittest
from session_classification_reference_v31 import Chunk, aggregate_session, boundary_errors


def chunk(start, values=(.8,.1,.1), domain='test-model', placement='wrist', width=10):
    return Chunk(start,start+width,domain,placement,values)


def run(chunks, **overrides):
    policy = dict(labels=('running','cycling','rowing'), domain='test-model', placement='wrist',
                  minimum_chunks=2, minimum_score=.6, minimum_margin=.2)
    policy.update(overrides)
    return aggregate_session(0,20,chunks,**policy)


class Tests(unittest.TestCase):
    def test_confident_mean(self):
        result=run([chunk(0),chunk(10,(.6,.3,.1))])
        self.assertEqual(result.label,'running')
        self.assertAlmostEqual(result.suggestions[0][1],.7)
        self.assertEqual(result.reason,'accepted')

    def test_conflicting_chunks_and_ties(self):
        result=run([chunk(0),chunk(10,(.1,.8,.1))],minimum_margin=0,minimum_score=0)
        self.assertIsNone(result.label)
        self.assertEqual(result.reason,'low_confidence')
        self.assertEqual([v[0] for v in result.suggestions],['cycling','running','rowing'])

    def test_margin_and_score_gate(self):
        for values, score, margin in [((.55,.4,.05),.6,.1),((.51,.49,0),.5,.1)]:
            result=run([chunk(0,values),chunk(10,values)],minimum_score=score,minimum_margin=margin)
            self.assertIsNone(result.label)
            self.assertEqual(len(result.suggestions),3)

    def test_domain_and_placement(self):
        for b in (chunk(10,domain='other'),chunk(10,placement='bicep')):
            result=run([chunk(0),b])
            self.assertEqual(result.reason,'domain_or_placement_mismatch')
            self.assertEqual(result.suggestions,())

    def test_gap_overlap_tail_and_order(self):
        for b in ([chunk(0),chunk(11)],[chunk(0),chunk(9)],[chunk(0,width=9),chunk(9,width=9)],
                  [chunk(10),chunk(0)],[chunk(0),chunk(10,width=5)]):
            result=run(b)
            self.assertEqual(result.reason,'incomplete_or_nonuniform_coverage')
            self.assertEqual(result.suggestions,())
        self.assertEqual(run([chunk(0)]).reason,'insufficient_chunks')
        self.assertEqual(run([]).reason,'insufficient_chunks')

    def test_invalid_probability_rows(self):
        for values in ((.9,.9,0),(-.1,.1,1),(float('nan'),0,1),(.8,.2), (True,0,0)):
            result=run([chunk(0),chunk(10,values)])
            self.assertEqual(result.reason,'invalid_probability_row')
            self.assertEqual(result.suggestions,())

    def test_invalid_policy(self):
        for policy in ({'labels':('x','x')},{'minimum_score':float('nan')},{'minimum_margin':2},
                       {'minimum_chunks':0},{'domain':''}):
            with self.subTest(policy=policy),self.assertRaises(ValueError):run([],**policy)

    def test_boundaries_and_latency(self):
        result=boundary_errors(100,200,90,195,230)
        self.assertEqual(result['start_error'],-10)
        self.assertEqual(result['end_error'],-5)
        self.assertEqual(result['decision_after_estimated_end'],35)
        self.assertEqual(result['decision_after_reference_end'],30)
        self.assertAlmostEqual(result['interval_iou'],95/110)
        self.assertEqual(boundary_errors(0,10,10,20,20)['interval_iou'],0)
        with self.assertRaises(ValueError):boundary_errors(100,200,90,195,190)


if __name__=='__main__':unittest.main()
