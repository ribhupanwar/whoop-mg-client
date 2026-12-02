"""Synthetic replay of NOOP #1008 clock-offset ambiguity; no sensor claims."""
import unittest

from whoop.research_history_clock_mapping import (
    ClockAnchor, RawHistoryObservation, map_constant_offset,
    wall_second_collisions, cross_session_index_disagreements,
)


class HistoryClockMappingTests(unittest.TestCase):
    def test_same_device_record_different_wall_times_across_offloads(self):
        raw1 = RawHistoryObservation("a", "chunk-1", 1787090366, 101, "abc")
        raw2 = RawHistoryObservation("b", "chunk-2", 1787090366, 101, "abc")
        a = map_constant_offset(raw1, ClockAnchor("a", 1787090366, 1787090381))
        b = map_constant_offset(raw2, ClockAnchor("b", 1787126776, 1787126824))
        self.assertEqual(a.estimated_wall_second, 1787090381)
        self.assertEqual(b.estimated_wall_second, 1787090414)
        self.assertEqual(raw1.device_second, raw2.device_second)
        self.assertEqual(raw1.raw_sha256, raw2.raw_sha256)

    def test_different_device_seconds_can_collide_in_wall_time(self):
        a = map_constant_offset(
            RawHistoryObservation("a", "1", 1000, 10, "hash-a"),
            ClockAnchor("a", 1000, 1015),
        )
        b = map_constant_offset(
            RawHistoryObservation("b", "1", 967, 11, "hash-b"),
            ClockAnchor("b", 967, 1015),
        )
        collisions = wall_second_collisions([a, b])
        self.assertEqual(len(collisions[1015]), 2)
        self.assertNotEqual(collisions[1015][0].observation.device_second,
                            collisions[1015][1].observation.device_second)

    def test_wrong_session_anchor_is_rejected(self):
        with self.assertRaises(ValueError):
            map_constant_offset(
                RawHistoryObservation("a", "1", 1000, 1, "a"),
                ClockAnchor("b", 1000, 1015),
            )

    def test_repeated_record_index_is_not_global_identity(self):
        observations = [
            RawHistoryObservation("a", "1", 1000, 9, "a"),
            RawHistoryObservation("b", "1", 1100, 9, "b"),
        ]
        self.assertIn(9, cross_session_index_disagreements(observations))

    def test_identical_replay_does_not_count_as_index_disagreement(self):
        observations = [
            RawHistoryObservation("a", "1", 1000, 9, "a"),
            RawHistoryObservation("b", "1", 1000, 9, "a"),
        ]
        self.assertEqual(cross_session_index_disagreements(observations), {})


if __name__ == "__main__":
    unittest.main()
