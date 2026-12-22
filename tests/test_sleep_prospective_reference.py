from contextlib import closing
import json
from pathlib import Path
import plistlib
import sqlite3
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

TOOLS = Path(__file__).resolve().parents[1] / "tools"
sys.path.insert(0, str(TOOLS))
from sleep_healthkit_reference import (BUNDLE, PREF_KEY, SLEEP_TYPE, interval,
                                      load_reference, timeline, unix, wake_day)
from sleep_prospective_python_replay import replay
from sleep_prospective_validation import (SCHEMA, binary_metrics, contract_hash,
                                          digest, freeze, receipt_sessions, score)

A = 1893549600
B = A + 7200


def row(a, b, category, source=BUNDLE, type_id=SLEEP_TYPE):
    return {"sourceBundle": source, "type": type_id, "startUnix": a, "endUnix": b,
            "values": {"categoryValue": category}}


def plist(path, rows):
    path.write_bytes(plistlib.dumps({PREF_KEY: json.dumps(rows).encode()}))


class HealthKitReferenceTests(unittest.TestCase):
    def test_timezone_offsets_midnight_and_subseconds(self):
        self.assertEqual(unix("2030-01-02T00:00:00.000001+05:30"),
                         unix("2030-01-01T18:30:00.000001Z"))
        self.assertEqual(wake_day(unix("2030-01-02T00:00:00+05:30")), "2030-01-01")
        self.assertEqual(wake_day(unix("2030-01-02T00:00:00.000001+05:30")), "2030-01-02")
        for bad in ("2030-01-02T00:00:00", True, float("nan"), 1.0000001):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                unix(bad)

    def test_bundle_provenance_duplicates_and_unsupported_stages(self):
        with TemporaryDirectory() as tmp:
            p = Path(tmp) / "import.plist"
            plist(p, [row(A, B, 0), row(A, B, 1),
                      row(A, B, "HKCategoryValueSleepAnalysisAsleepUnspecified"),
                      row(A, A+1, 2), row(A, B, 4), row(A, B, 5),
                      row(A, B, 2, "WHOOP"), row(A, B, 2, BUNDLE, "bad")])
            spans, audit = load_reference(p)
            self.assertEqual(audit, {"awake": 1, "asleep": 1, "in_bed": 1,
                                     "exact_duplicates": 1, "unsupported_category": 2})
            self.assertEqual({s.label for s in spans}, {"awake", "asleep", "in_bed"})
            plist(p, [row(A, A, 2)])
            with self.assertRaisesRegex(ValueError, "empty or reversed"):
                load_reference(p)

    def test_overlap_union_conflict_zero_width_and_clip(self):
        labels = [interval(0, 5, "asleep"), interval(1, 3, "asleep"),
                  interval(3, 6, "awake"), interval(6, 7, "asleep"),
                  interval(7, 11, "in_bed"), interval(11, 15, "awake")]
        result = tuple(timeline(labels, unix(2), unix(12)))
        totals = {s: sum((p.end-p.start) / 10**6 for p in result if p.label == s)
                  for s in ("asleep", "conflict", "awake", "unknown")}
        self.assertEqual(totals, {"asleep": 2, "conflict": 2, "awake": 2, "unknown": 4})
        self.assertEqual(sum(totals.values()), 10)

    def test_binary_comparison_does_not_assume_missing_is_awake(self):
        reference = tuple(timeline([interval(0, 6, "asleep"), interval(6, 10, "awake")],
                                   unix(0), unix(12)))
        pred = tuple(timeline([interval(0, 3, "asleep"), interval(3, 7, "awake")],
                              unix(0), unix(12)))
        m = binary_metrics(reference, pred)
        self.assertEqual(m["missing_prediction_seconds"], 3)
        self.assertEqual(m["scored_seconds"], 7)
        self.assertEqual(m["asleep_signed_seconds_common"], -3)
        self.assertAlmostEqual(m["agreement"], 4/7)


class ProspectiveTests(unittest.TestCase):
    def setUp(self):
        self.frozen = freeze("a"*40, "b"*40, A-1, A)
        self.reference = (interval(A, B, "in_bed"), interval(A, B, "asleep"))
        self.baseline = {interval(A, B, "session"): (interval(A, B, "asleep"),)}
        self.sessions = {"baseline": self.baseline, "candidate": self.baseline}
        self.full = lambda a, b: b-a

    def test_pairing_coverage_cutoff_and_no_scoring_without_labels(self):
        check = lambda spans, coverage: list(score(self.frozen, spans, self.sessions, coverage))[0]
        self.assertEqual(check(self.reference, self.full)["status"], "paired")
        self.assertEqual(check(self.reference, lambda a,b: 5760)["status"], "paired")
        self.assertEqual(check(self.reference, lambda a,b: 5759)["status"], "raw_coverage_below_80_percent")
        self.assertEqual(check(self.reference[:1], self.full)["status"],
                         "reference_label_coverage_below_80_percent")
        self.assertEqual(check((interval(A-1,B,"in_bed"), self.reference[1]), self.full)["status"],
                         "pre_frozen_cutoff")
        self.assertEqual(check(self.reference+(interval(A+150,A+151,"awake"),), self.full)["status"],
                         "reference_label_conflict")

    def test_multiple_fragments_or_duplicate_reference_do_not_get_forced_pair(self):
        self.sessions["candidate"] = {interval(A, A+3600, "session"): (),
                                      interval(A+3600, B, "session"): ()}
        result = list(score(self.frozen, self.reference, self.sessions, self.full))[0]
        self.assertEqual(result["arms"]["candidate"]["candidate_count"], 2)
        self.assertEqual(result["status"], "not_comparable")
        refs = self.reference+(interval(A+1, B-1, "in_bed"),)
        self.assertTrue(all(r["status"] == "ambiguous_reference" for
                            r in score(self.frozen, refs, self.sessions, self.full)))

    def test_prediction_abstention_cannot_be_ranked(self):
        self.sessions["candidate"] = {interval(A, B, "session"): (interval(A,A+6000,"asleep"),)}
        result = list(score(self.frozen, self.reference, self.sessions, self.full))[0]
        self.assertEqual(result["status"], "not_comparable")
        self.assertEqual(result["arms"]["candidate"]["missing_prediction_seconds"], 1200)

    def test_receipt_fails_closed_on_archive_contract_revision_or_range(self):
        receipt = {"schema": SCHEMA, "contract_sha256": contract_hash(self.frozen),
                   "revision": "a"*40, "archive_sha256": "archive", "healthkit_sha256":"reference",
                   "sessions": [{"start": A, "end": B, "binary_intervals": []}]}
        self.assertEqual(len(receipt_sessions(receipt,self.frozen,"baseline","archive","reference")), 1)
        for failed_key in ("schema", "contract_sha256", "revision", "archive_sha256", "healthkit_sha256"):
            with self.subTest(key=failed_key), self.assertRaisesRegex(ValueError, "does not match"):
                receipt_sessions(dict(receipt, **{failed_key:"wrong"}),self.frozen,"baseline","archive","reference")
        receipt["sessions"][0]["binary_intervals"] = [{"start": A-1, "end": B, "label": "asleep"}]
        with self.assertRaisesRegex(ValueError, "outside session"):
            receipt_sessions(receipt,self.frozen,"baseline","archive","reference")


    def test_replay_actual_python_sleep_and_staging_from_sqlite(self):
        import sleep_phase3_parity as fixture
        from replay_sleep_wake_shadow import observation
        from whoop.health import detect_sleep
        from whoop.sleep_stage import stage_sleep

        snapshot = dict(fixture.SNAPSHOT, start_unix=fixture.SNAPSHOT["start_unix"]-5*3600)
        scenario = next(s for s in snapshot["cases"] if s["name"] == "plain_cross_midnight")

        def persisted():
            for r in fixture.records(snapshot, scenario):
                h = r.header
                yield h.unix, json.dumps({
                    "header":{"version":h.version,"flags":h.flags,"recordIndex":h.record_index,
                              "unix":h.unix,"subsecQ15":h.subsec_q15},
                    "heartRate":r.heart_rate,"rrIntervalsMS":r.rr_intervals_ms,
                    "rrPaddingValid":r.rr_padding_valid,"dynamicAccelG":r.dynamic_accel_g,
                    "gravityXG":0,"gravityYG":0,"gravityZG":1,"sleepState":r.sleep_state,
                })

        start = snapshot["start_unix"]+900
        window = interval(start,start+10800,"in_bed")
        with closing(sqlite3.connect(":memory:")) as db:
            db.execute("CREATE TABLE history_sample(unix INTEGER PRIMARY KEY,payload TEXT NOT NULL)")
            db.executemany("INSERT INTO history_sample values (?,?)", persisted())
            sessions = replay(db, [window], detect_sleep, stage_sleep, observation)
        self.assertEqual(len(sessions),1)
        entry = sessions[0]
        self.assertGreaterEqual(entry["end"]-entry["start"], 3600)
        self.assertTrue(entry["binary_intervals"])
        self.assertTrue(any(i["label"] == "asleep" for i in entry["binary_intervals"]))
        self.assertTrue(all(entry["start"] <= i["start"] < i["end"] <= entry["end"]
                            for i in entry["binary_intervals"]))

    def test_cli_from_healthkit_and_sqlite_with_bound_reports(self):
        with TemporaryDirectory() as tmp:
            t = Path(tmp)
            dbpath = t/"snapshot.sqlite"
            with sqlite3.connect(dbpath) as db:
                db.execute("CREATE TABLE history_sample(unix INTEGER PRIMARY KEY)")
                db.executemany("INSERT INTO history_sample values (?)", ((i,) for i in range(A, B)))
            db.close()
            health = t/"health.plist"
            plist(health, [row(A,B,0),row(A,B,1)])
            contract = t/"frozen.json"
            contract.write_text(json.dumps(self.frozen))
            for arm, rev in self.frozen["revisions"].items():
                receipt = {"schema":SCHEMA,"contract_sha256":contract_hash(self.frozen),
                           "revision":rev,"archive_sha256":digest(dbpath),"healthkit_sha256":digest(health),"sessions":[{"start":A,
                           "end":B,"binary_intervals":[{"start":A,"end":B,"label":"asleep"}]}]}
                (t/arm).write_text(json.dumps(receipt))
            out = t/"out"
            cmd = [sys.executable,"-B",str(TOOLS/"sleep_prospective_validation.py"),"score",
                   "--contract",str(contract),"--archive",str(dbpath),"--healthkit",str(health),
                   "--baseline",str(t/"baseline"),"--candidate",str(t/"candidate"),"--output",str(out),
                   "--contract-sha256",contract_hash(self.frozen)]
            bad = subprocess.run(cmd[:-1]+["wrong"],capture_output=True)
            self.assertNotEqual(bad.returncode,0)
            self.assertFalse(out.exists())
            subprocess.run(cmd, check=True, capture_output=True)
            result = json.loads(out.read_text())
            self.assertEqual(result["counts"], {"paired":1})
            self.assertEqual(result["nights"][0]["arms"]["baseline"]["agreement"],1)
            self.assertNotEqual(subprocess.run(cmd,capture_output=True).returncode,0)
