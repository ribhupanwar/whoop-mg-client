"""Synthetic regression cases. No vendor archives or account data required."""
import io
import unittest
import zipfile

from tools.ipa_workout_sport_trace import catalog_check, check_select
from tools.research.workout_sport_evidence import compare, observation


class SportSelectionTests(unittest.TestCase):
    def test_catalog_size_and_identity(self):
        for data in (b"[]", bytes(3194)):
            buf = io.BytesIO()
            with zipfile.ZipFile(buf, "w") as archive:
                archive.writestr("Payload/Whoop.app/sports.json", data)
            with self.subTest(size=len(data)), self.assertRaises(ValueError):
                catalog_check(buf)

    def test_check_registers_condition_and_fields(self):
        # Synthetic local slots 0 and 8, destination offset 16.
        words = [0xB94003E8, 0x7100051F, 0xF94007E8, 0x9A8803E8, 0xF9000A68]
        check_select(words, 0, 8, 16)
        for i, mask in enumerate((1, 1024, 1024, 4096, 32)):
            with self.subTest(instruction=i), self.assertRaises(ValueError):
                bad = words[:]
                bad[i] ^= mask
                check_select(bad, 0, 8, 16)
        with self.assertRaises(ValueError):
            check_select(words[:-1], 0, 8, 16)

    def test_check_offsets(self):
        for slots in [(2, 8, 16), (0, 4, 16), (0, 8, 7), (0, -8, 16), (0, 8, 32768)]:
            with self.subTest(slots=slots), self.assertRaisesRegex(ValueError, "offset"):
                check_select([], *slots)


def sample(sport=-1, key=12345678, source="auto", flag=True):
    return dict(activityId=key, sportId=sport, source=source, autoDetected=flag)


class WorkoutSportEvidenceTests(unittest.TestCase):
    def test_optional_and_explicit_zero_are_distinct(self):
        row = sample()
        del row["sportId"]
        self.assertIsNone(observation(row)[1][0])
        for old, new in [(row, sample(0)), (sample(None), sample(63)), (sample(-1), sample(None))]:
            self.assertEqual(compare([old], [new])["changes"], {"optional_presence_changed": 1})

    def test_observed_zero_is_a_value(self):
        result = compare([sample()], [sample(0)])
        self.assertEqual(result["changes"], {"generic_to_nonnegative_same_auto_markers": 1})
        self.assertFalse(result["classifier_origin_proven"])
        self.assertNotIn("12345678", str(result))

    def test_later_edit_unknown_and_absent_flags_stay_separate(self):
        for source, flag in [("user", True), ("external", True), ("auto+user", True),
                             (None, True), ("auto", None), ("auto", False)]:
            other = sample(45, source=source, flag=flag)
            self.assertEqual(compare([sample()], [other])["changes"],
                             {"generic_to_nonnegative_other_or_unknown_markers": 1})

    def test_do_not_join_synthetic_or_unrelated_ids(self):
        left = [sample(key=None), sample(key=0), sample(key=2)]
        right = [sample(1, key=None), sample(1, key=0), sample(1, key=3)]
        result = compare(left, right)
        self.assertEqual((result["matched"], result["before_only"], result["after_only"]), (0, 1, 1))
        self.assertEqual((result["unusable_before"], result["unusable_after"]), (2, 2))
        self.assertFalse(result["changes"])

    def test_duplicate_ids_fail_closed(self):
        with self.assertRaisesRegex(ValueError, "Duplicate"):
            compare([sample(), sample(0)], [])

    def test_invalid_and_flattened_inputs_fail(self):
        for row in [sample(True), sample(3.5), sample(key=True), sample(key=-1),
                    sample(key=2**64), sample(2**63), sample(source=9), sample(flag=1),
                    {"sportId": 0, "id": 123}, {"sport_name": "running"}, "invalid", {}]:
            with self.subTest(row=row), self.assertRaises(ValueError):
                compare([row], [])
        with self.assertRaises(ValueError):
            compare({}, [])

    def test_order_does_not_create_changes(self):
        rows = [sample(0, 3), sample(63, 1)]
        self.assertEqual(compare(rows, rows[::-1])["changes"], {})
        self.assertEqual(compare([sample(63)], [sample(45)])["changes"], {"other_id_change": 1})
