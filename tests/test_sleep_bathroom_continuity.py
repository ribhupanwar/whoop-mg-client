"""Synthetic dense one-second records, shared by specification with the Swift tests."""

from datetime import datetime, timedelta, timezone
import unittest

from whoop.health import detect_sleep, merge_nocturnal_periods
from whoop.records import RecordHeader, V18Sample


IST = timedelta(hours=5, minutes=30)
DEPARTURE = int(datetime(2026, 12, 1, 6, 21, tzinfo=timezone(IST)).timestamp())
ONSET = DEPARTURE - 7 * 3600


def capture(gap_minutes, return_minutes, interruption="bathroom", return_state=2):
    resume = DEPARTURE + gap_minutes * 60
    wake = resume + return_minutes * 60

    def rows(start, end, hr, motion, state, worn=True):
        return [
            V18Sample(RecordHeader(18, 0x80 if worn else 0, t, t, 0), hr,
                      dynamic_accel_g=motion, gravity_g=(0, 0, 1), sleep_state=state)
            for t in range(start, end)
        ]

    gap = {
        "bathroom": (78, 0.22, 3, True),
        "workout": (108, 0.22, 3, True),
        "off-wrist": (0, 0.22, 3, False),
    }
    return (
        rows(ONSET - 600, ONSET, 85, 0.3, 0)
        + rows(ONSET, DEPARTURE, 55, 0.008, 2)
        + (rows(DEPARTURE, resume, *gap[interruption]) if interruption != "missing" else [])
        + rows(resume, wake, 55, 0.008, return_state)
        + rows(wake, wake + 600, 83, 0.22, 3)
    ), wake


class BathroomContinuityTests(unittest.TestCase):
    def test_resumed_sleep_durations(self):
        for minutes in (10, 17, 30, 45):
            with self.subTest(minutes=minutes):
                rows, wake = capture(7, minutes)
                periods = merge_nocturnal_periods(detect_sleep(rows, tz_offset=IST), rows, tz_offset=IST)
                self.assertEqual([(p.start_unix, p.end_unix + 1) for p in periods],
                                 [(ONSET, wake)])

    def test_long_morning_lie_in_stays_separate(self):
        rows, wake = capture(20, 162)
        periods = merge_nocturnal_periods(detect_sleep(rows, tz_offset=IST), rows, tz_offset=IST)
        self.assertEqual([(p.start_unix, p.end_unix + 1) for p in periods],
                         [(ONSET, DEPARTURE), (DEPARTURE + 1200, wake)])

    def test_unobserved_or_unsafe_interruption_does_not_extend_night(self):
        for gap, interruption in ((12, "missing"), (7, "off-wrist"), (7, "workout")):
            for minutes in (10, 45):
                with self.subTest(interruption=interruption, minutes=minutes):
                    rows, _ = capture(gap, minutes, interruption)
                    periods = merge_nocturnal_periods(detect_sleep(rows, tz_offset=IST), rows, tz_offset=IST)
                    self.assertEqual(periods[0].end_unix + 1, DEPARTURE)

    def test_quiet_wake_cannot_extend_night(self):
        for state in (0, 1, 3):
            with self.subTest(state=state):
                rows, _ = capture(7, 17, return_state=state)
                self.assertEqual(detect_sleep(rows, tz_offset=IST)[0].end_unix + 1, DEPARTURE)

    def test_late_archive_replay_is_idempotent(self):
        rows, wake = capture(7, 10)
        partial = [s for s in rows if s.unix < DEPARTURE + 420]
        original = detect_sleep(partial, tz_offset=IST)
        self.assertEqual(original[0].end_unix + 1, DEPARTURE)
        fresh = detect_sleep(rows, tz_offset=IST)
        self.assertEqual(fresh[0].end_unix + 1, wake)
        self.assertEqual(detect_sleep(rows + partial + rows, tz_offset=IST), fresh)
