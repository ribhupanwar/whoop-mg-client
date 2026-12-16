import unittest
from tools.activity_online_report import online_report


class OnlineReportTests(unittest.TestCase):
    def test_latency_and_offline_exclusion(self):
        windows = [(i*500, (i+1)*500, y, True) for i,y in enumerate(
            ('running', 'running', None, 'running', None, None, 'cycling', 'cycling'))]
        report = online_report(windows)
        self.assertEqual(report['episode_count'], 2)
        self.assertEqual(report['confirmed'], dict(n=2, mean_s=20, max_s=20))
        self.assertEqual(report['end_decision_delay'], dict(n=1, mean_s=20, max_s=20))
        self.assertEqual(report['end_reasons'], {'pause_limit': 1, 'stream_end': 1})
        self.assertEqual((report['pause_events'], report['resume_events']), (2, 1))

    def test_no_inferred_end_delay_from_sensor_gap(self):
        windows = [(0,500,'running',True),(500,1000,'running',True),(2000,2500,None,False)]
        report = online_report(windows)
        self.assertEqual(report['end_reasons'], {'gap': 1})
        self.assertEqual(report['end_decision_delay'], dict(n=0, mean_s=None, max_s=None))
        self.assertEqual(online_report([])['confirmed']['n'], 0)
