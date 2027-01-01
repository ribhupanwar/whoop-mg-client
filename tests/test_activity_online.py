import itertools
import unittest

from whoop.accuracy.activity_online import Event, OnlineActivityReference
from tools.benchmark_activity_mhealth_stream import Episode, WIDTH, episodes


def feed(detector, labels):
    return [e for i, label in enumerate(labels)
            for e in detector.consume(i*WIDTH, (i+1)*WIDTH,
                                      None if label == 'invalid' else label, label != 'invalid')]


class OnlineTests(unittest.TestCase):
    def test_confirm_pause_resume_and_end(self):
        d = OnlineActivityReference()
        events = feed(d, ('running', 'running', None, 'running', None, None))
        self.assertEqual(events, [
            Event('confirmed', 'running', 0, 1000, 1000),
            Event('paused', 'running', 0, 1000, 1500),
            Event('resumed', 'running', 0, 2000, 2000),
            Event('paused', 'running', 0, 2000, 2500),
            Event('ended', 'running', 0, 2000, 3000, 'pause_limit')])
        self.assertEqual(d.finish(), [])

    def test_candidate_does_not_emit_pause_or_end(self):
        self.assertEqual(feed(OnlineActivityReference(), ('running', None, None)), [])
        events = feed(OnlineActivityReference(), ('running', None, 'running'))
        self.assertEqual(events, [Event('confirmed', 'running', 0, 1500, 1500)])

    def test_hard_boundaries_and_duplicate_windows(self):
        for label, valid, reason in [('rest', True, 'non_target'), ('cycling', True, 'competing'),
                                     ('running', False, 'invalid')]:
            d = OnlineActivityReference()
            feed(d, ('running', 'running'))
            with self.assertRaises(ValueError):
                d.consume(500, 1000, 'running')
            self.assertEqual(d.consume(1000, 1500, label, valid),
                             [Event('ended', 'running', 0, 1000, 1500, reason)])
        d = OnlineActivityReference()
        feed(d, ('running', 'running'))
        self.assertEqual(d.consume(2000, 2500, 'running'),
                         [Event('ended', 'running', 0, 1000, 2500, 'gap')])
        self.assertEqual(d.finish(), [])

    def test_eof_not_live_end_and_close_idempotent(self):
        d = OnlineActivityReference()
        feed(d, ('cycling', 'cycling', None))
        self.assertEqual(d.finish(), [Event('ended', 'cycling', 0, 1000, 1500, 'stream_end')])
        self.assertEqual(d.finish(), [])
        with self.assertRaises(ValueError):
            d.consume(1500, 2000, 'cycling')

    def test_exhaustive_batch_parity(self):
        for minimum, bridge in ((1, 0), (2, 1), (3, 2)):
            for labels in itertools.product(('running', 'cycling', None, 'rest', 'invalid'), repeat=6):
                d = OnlineActivityReference(minimum=minimum, bridge=bridge)
                events = feed(d, labels) + d.finish()
                actual = [Episode(e.label, e.start, e.end) for e in events if e.kind == 'ended']
                windows = [(i*WIDTH, (i+1)*WIDTH, None if y == 'invalid' else y, y != 'invalid')
                           for i,y in enumerate(labels)]
                self.assertEqual(actual, episodes(windows, minimum, bridge))
                self.assertEqual(sum(e.kind == 'confirmed' for e in events), len(actual))
                self.assertTrue(all(e.observed_at >= e.end for e in events))


if __name__ == '__main__':
    unittest.main()
