import copy
import json
import unittest
from zoneinfo import ZoneInfo
from tools import research_activity_workout_log_bridge as b

HEADER = "title,start_time,end_time,exercise_title,set_index,set_type,reps\n"
HEVY = (HEADER +
        'Push,"16 Dec 2026, 07:00","16 Dec 2026, 08:00",Bench Press (Barbell),0,normal,8\n' +
        'Push,"16 Dec 2026, 07:00","16 Dec 2026, 08:00",Incline Bench Press,0,normal,10\n').encode()
HASH = "a"*64
MHASH = "b"*64


def native():
    return {"format": "strap-mg-labelled-strength-v1",
            "clock": "first_live_r21_header_relative_ms",
            "annotation_source": "independent", "consent_confirmed": True,
            "rep_event_kind": "completion", "targets": ["squat", "chest_press"],
            "captures": [{"participant": "p1", "split": "training",
                          "capture": "one.jsonl", "sha256": "c"*64,
                          "annotations": [
                              {"start_ms": 1000, "end_ms": 10000,
                               "label": "chest_press", "reps": 8,
                               "rep_events_ms": list(range(2000, 10000, 1000))},
                              {"start_ms": 10000, "end_ms": 20000,
                               "label": "squat", "reps": 10}]}]}


def links(*items):
    return {"format": "strap-workout-log-links-v1", "consent_confirmed": True,
            "link_source": "independent-observer", "log_sha256": HASH,
            "manifest_sha256": MHASH,
            "links": [{"row": r, "capture_index": c, "annotation_index": a}
                      for r, c, a in items]}


class WorkoutLogTests(unittest.TestCase):
    def hevy(self):
        return {"source": "hevy-csv", "sha256": HASH,
                "rows": b.read_hevy(HEVY, ZoneInfo("Asia/Kolkata"))}

    def test_hevy_workout_timestamps_not_set_timestamps(self):
        rows = self.hevy()["rows"]
        self.assertEqual(rows[0]["family"], "chest_press")
        self.assertEqual(rows[0]["workout_start"].isoformat(), "2026-12-16T01:30:00+00:00")
        self.assertEqual(rows[0]["workout_start"], rows[1]["workout_start"])
        self.assertNotIn("set_start", rows[0])
        self.assertIsNone(rows[1]["family"])
        report = b.inventory(self.hevy())
        self.assertEqual(report["nativeTrainingAnnotationsCreated"], 0)
        self.assertEqual(report["exerciseFamilies"]["@unknown"], 1)

    def test_naive_and_dst_rejection(self):
        with self.assertRaisesRegex(ValueError, "timezone"):
            b.read_hevy(HEVY)
        for t in ("2026-11-01T01:30:00", "2026-03-08T02:30:00"):
            with self.assertRaisesRegex(ValueError, "ambiguous or nonexistent"):
                b._timestamp(t, ZoneInfo("America/New_York"))
        self.assertEqual(b._timestamp("2026-11-01T01:30:00-04:00", None).isoformat(),
                         "2026-11-01T05:30:00+00:00")

    def test_boostcamp_plans_and_skipped_are_not_actual(self):
        row = {"exercise": "Squat", "set_index": 0,
               "workout_start": "2026-12-16T07:00:00+05:30",
               "workout_end": "2026-12-16T08:00:00+05:30"}
        payload = {"format": "strap-boostcamp-manual-v1", "provenance": "owner-transcribed",
                   "sets": [{**row, "status": "planned", "target_reps": 10},
                            {**row, "status": "completed", "actual_reps": 10}]}
        rows = b.read_boostcamp(json.dumps(payload))
        log = {"source": "boostcamp-manual-v1", "sha256": HASH, "rows": rows}
        out = b.audit_links(log, native(), links((1, 0, 1)), MHASH)
        self.assertEqual(out["outcomes"], {"notCompleted": 1})
        out = b.audit_links(log, native(), links((2, 0, 1)), MHASH)
        self.assertEqual(out["outcomes"]["corroborated"], 1)
        payload["sets"][0]["actual_reps"] = 10
        with self.assertRaisesRegex(ValueError, "plan/skip"):
            b.read_boostcamp(json.dumps(payload))

    def test_explicit_links_and_unknowns(self):
        out = b.audit_links(self.hevy(), native(), links((1, 0, 0), (2, 0, 1)), MHASH)
        self.assertEqual(out["outcomes"]["corroborated"], 1)
        self.assertEqual(out["outcomes"]["withIndependentRepEvents"], 1)
        self.assertEqual(out["outcomes"]["unsupportedOrNegative"], 1)
        self.assertFalse(out["sensorCoverageVerified"])
        self.assertFalse(out["productionEligible"])
        self.assertEqual(out["nativeTrainingAnnotationsCreated"], 0)
        self.assertNotIn("one.jsonl", json.dumps(out))

    def test_mismatches_and_duplicate_links(self):
        m = native()
        m["captures"][0]["annotations"][0].pop("rep_events_ms")
        m["captures"][0]["annotations"][0]["reps"] = 9
        out = b.audit_links(self.hevy(), m, links((1, 0, 0)), MHASH)
        self.assertEqual(out["outcomes"], {"repMismatch": 1})
        out = b.audit_links(self.hevy(), native(), links((1, 0, 1)), MHASH)
        self.assertEqual(out["outcomes"], {"labelMismatch": 1})
        with self.assertRaisesRegex(ValueError, "reused"):
            b.audit_links(self.hevy(), native(), links((1, 0, 0), (2, 0, 0)), MHASH)
        with self.assertRaisesRegex(ValueError, "reused"):
            b.audit_links(self.hevy(), native(), links((1, 0, 0), (1, 0, 1)), MHASH)

    def test_provenance_and_leakage(self):
        with self.assertRaisesRegex(ValueError, "hash-pinned"):
            b.audit_links(self.hevy(), native(), {**links(), "log_sha256": "d"*64}, MHASH)
        with self.assertRaisesRegex(ValueError, "independent"):
            b.audit_links(self.hevy(), {**native(), "annotation_source": "log"}, links(), MHASH)
        m = native()
        cap = copy.deepcopy(m["captures"][0])
        cap.update(split="test", capture="two.jsonl", sha256="d"*64)
        m["captures"].append(cap)
        with self.assertRaisesRegex(ValueError, "leakage"):
            b.validate_native(m)
        m = native()
        m["captures"][0]["annotations"][1]["start_ms"] = 9000
        with self.assertRaisesRegex(ValueError, "interval"):
            b.validate_native(m)

    def test_bad_schema_and_exact_labels(self):
        with self.assertRaisesRegex(ValueError, "header"):
            b.read_hevy(b"exercise,reps\nSquat,10\n")
        self.assertIsNone(b.canonical("Incline Bench Press (Barbell)"))
        self.assertIsNone(b.canonical("Front Squat"))
        self.assertIsNone(b.canonical("Squat Machine"))
        self.assertEqual(b.canonical(" BENCH   PRESS (BARBELL) "), "chest_press")
        with self.assertRaisesRegex(ValueError, "reps"):
            b.read_hevy(HEVY.replace(b",8\n", b",8.5\n"), ZoneInfo("Asia/Kolkata"))


if __name__ == "__main__":
    unittest.main()
