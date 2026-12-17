"""Causal replay diagnostics for the existing MHEALTH stream benchmark."""
from collections import Counter
import statistics

from whoop.accuracy.activity_online import OnlineActivityReference
from tools.benchmark_activity_mhealth_stream import Episode, HZ, WIDTH, episodes


def online_report(predictions, minimum=2, bridge=1):
    predictions = list(predictions)
    detector = OnlineActivityReference(WIDTH, minimum, bridge)
    events = [event for window in predictions for event in detector.consume(*window)]
    events += detector.finish()
    ended = [e for e in events if e.kind == 'ended']
    grouped = [Episode(e.label, e.start, e.end) for e in ended]
    if grouped != episodes(predictions, minimum, bridge):
        raise AssertionError('online/batch episode mismatch')

    def stats(values):
        return (dict(n=len(values), mean_s=statistics.mean(values), max_s=max(values))
                if values else dict(n=0, mean_s=None, max_s=None))

    return dict(
        episode_count=len(grouped),
        confirmed=stats([(e.observed_at-e.start)/HZ for e in events if e.kind == 'confirmed']),
        end_decision_delay=stats([(e.observed_at-e.end)/HZ for e in ended
                                  if e.reason in ('competing', 'non_target', 'pause_limit')]),
        end_reasons=dict(Counter(e.reason for e in ended)),
        pause_events=sum(e.kind == 'paused' for e in events),
        resume_events=sum(e.kind == 'resumed' for e in events),
    )
