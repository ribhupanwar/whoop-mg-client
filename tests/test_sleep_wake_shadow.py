import unittest

from whoop.sleep_wake_shadow import WakeRow, evaluate_end, stage_support


def synth(tail):
    rows = [WakeRow(t, 61, .007, True, 2, True) for t in range(700, 1000)]
    for i, (hr, motion, rr, state) in enumerate(tail):
        for t in range(1000+i*60, 1000+(i+1)*60):
            rows.append(WakeRow(t, hr, motion, rr, state, True))
    return rows


quiet = (62, .008, True, 3)
returned = (62, .008, True, 2)
active = (85, .06, True, 3)


class WakeShadowTests(unittest.TestCase):
    def test_positive_resumption_and_final_wake(self):
        r = evaluate_end(synth([quiet, returned, returned, active, active]), 500, 1000)
        self.assertEqual((r.end_exclusive, r.reason), (1180, "positive_resumption"))

    def test_quiet_band_up_is_not_a_declaration_of_sleep(self):
        rows = synth([quiet, quiet, quiet, quiet, active, active])
        self.assertEqual(evaluate_end(rows, 500, 1000).end_exclusive, 1000)
        alt = evaluate_end(rows, 500, 1000, allow_quiet_up=True)
        self.assertEqual((alt.end_exclusive, alt.reason), (1240, "quiet_up_counterfactual"))

    def test_early_sustained_wake_wins_even_after_quiet_rest(self):
        rows = synth([active, active, quiet, quiet, returned, returned, active, active])
        r = evaluate_end(rows, 500, 1000, allow_quiet_up=True)
        self.assertEqual((r.end_exclusive, r.reason), (1000, "early_sustained_wake"))

    def test_no_later_wake_or_missing_rr_cannot_extend(self):
        missing_rr = (62, .008, False, 3)
        for tail in ([quiet]*18, [missing_rr]*4 + [active, active]):
            with self.subTest(tail=tail):
                self.assertEqual(evaluate_end(synth(tail), 500, 1000,
                                              allow_quiet_up=True).end_exclusive, 1000)

    def test_missing_seconds_and_duplicate_packets_fail_closed(self):
        rows = synth([quiet, returned, returned, active, active])
        for change in ([r for r in rows if not 1080 <= r.unix < 1090], rows+[rows[-1]]):
            self.assertEqual(evaluate_end(change, 500, 1000).end_exclusive, 1000)

    def test_fragmented_positive_hints_do_not_count_as_resumption(self):
        rows = synth([quiet, returned, quiet, returned, active, active])
        self.assertEqual(evaluate_end(rows, 500, 1000).end_exclusive, 1000)

    def test_missing_transition_and_terminal_active_gap_are_not_sleep(self):
        base = synth([returned, returned, returned, active, active])
        self.assertEqual(evaluate_end(base, 500, 1000).reason, "no_exact_terminal_transition")
        rows = synth([quiet, returned, returned, active, active])
        gap = [row for row in rows if not 1210 <= row.unix < 1220]
        self.assertEqual(evaluate_end(gap, 500, 1000).end_exclusive, 1000)


    def test_stage_support_preserves_missing_and_does_not_bridge_gaps(self):
        rows = [WakeRow(10, 61, .008, False, 2, True),
                WakeRow(11, 61, None, True, 2, True),
                WakeRow(14, 64, .008, True, 2, True)]
        report = stage_support(rows, [(10, 13, "light"), (14, 15, "rem")])
        self.assertEqual(report["contiguous_stage_transitions"], 0)
        self.assertEqual(report["stage_evidence"]["light"],dict(nominal_seconds=3,
            observed_seconds=2, usable_hr_motion_seconds=1, rr_supported_seconds=0))
        self.assertEqual(report["stage_evidence"]["rem"]["rr_supported_seconds"],1)


if __name__ == "__main__":
    unittest.main()
