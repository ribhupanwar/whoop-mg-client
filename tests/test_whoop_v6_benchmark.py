import unittest

from tools.whoop_v6_benchmark import (
    deduplicated_whoop_derived_strain,
    load_strain_lookup,
    parse_whoop_timestamp,
    reserve_chronological_held_out,
    summarize_errors,
)


class WhoopV6BenchmarkTests(unittest.TestCase):
    def test_timezone_timestamp_parsing_and_held_out_split(self):
        # 2026-12-12 05:30:00 UTC+05:30 == 2026-12-12 00:00:00 UTC
        ts_ist = parse_whoop_timestamp("2026-12-12 05:30:00", "UTC+05:30")
        ts_utc = parse_whoop_timestamp("2026-12-12 00:00:00", "UTC")
        self.assertEqual(ts_ist, ts_utc)

        days = [f"2026-12-{d:02d}" for d in range(1, 13)]
        ho = reserve_chronological_held_out(days, held_out_days=6)
        self.assertEqual(ho, {f"2026-12-{d:02d}" for d in range(7, 13)})

    def test_error_summary_math(self):
        s = summarize_errors([-2.0, 4.0, -6.0])
        self.assertEqual(s.n, 3)
        self.assertAlmostEqual(s.mae, 4.0)
        self.assertAlmostEqual(s.med_ae, 4.0)
        self.assertAlmostEqual(s.bias, -4.0 / 3.0)

    def test_disjoint_partial_syncs_accumulate_and_duplicates_do_not_double_count(self):
        lookup = load_strain_lookup()
        self.assertGreater(len(lookup), 100)
        base = 1_796_700_000
        morning = [(base + s, 145.0) for s in range(1800)]
        afternoon = [(base + 18_000 + s, 145.0) for s in range(1800)]

        s_morning = deduplicated_whoop_derived_strain(morning, 60.0, 185.0, lookup)
        s_afternoon = deduplicated_whoop_derived_strain(afternoon, 60.0, 185.0, lookup)
        s_combined = deduplicated_whoop_derived_strain(morning + afternoon, 60.0, 185.0, lookup)
        s_duplicated = deduplicated_whoop_derived_strain(morning + morning + afternoon, 60.0, 185.0, lookup)

        self.assertGreater(s_combined, max(s_morning, s_afternoon))
        self.assertAlmostEqual(s_combined, s_duplicated, places=6)


if __name__ == "__main__":
    unittest.main()
