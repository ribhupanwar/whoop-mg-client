"""Synthetic-only regression for the exact optional trace export in the capture script."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import uuid


MARKER = "SYNTHETIC_NOT_ALLOWED"
SCRIPT = Path(__file__).with_name("run_ios_capture.sh").read_text(encoding="utf-8")
EXPORTER = SCRIPT.split("<<'PYTRACE'\n", 1)[1].split("\nPYTRACE\n", 1)[0]


@unittest.skipUnless(hasattr(os, "O_NOFOLLOW") and hasattr(os, "O_DIRECTORY"),
                     "The trace copy runs only on the Unix simulator host.")
class TabNavigationTraceExportTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.source = self.root / "source"
        self.source.mkdir()
        self.destination = self.root / "destination"
        self.row = {
            "ordinal": 0, "uptime": 12.5, "event": "actionEntry",
            "snapshot": {
                "rootID": "00000000-0000-0000-0000-000000000001",
                "tab": "home", "requested": "more", "homeDepth": 0,
                "homeTop": "empty", "healthDepth": 0, "moreDepth": 0,
                "barTop": 815, "viewportWidth": 420,
            },
        }

    def path(self, scenario="fresh"):
        return self.source / f"tab-navigation-{scenario}-{uuid.uuid4()}.jsonl"

    def write(self, raw, scenario="fresh"):
        path = self.path(scenario)
        path.write_text(raw + "\n", encoding="utf-8")
        return path

    def export(self):
        subprocess.run([sys.executable, "-c", EXPORTER, str(self.source), str(self.destination)], check=True)
        return {p.name: p.read_bytes() for p in self.destination.iterdir()} if self.destination.exists() else {}

    def test_valid_values_survive_canonical_export_and_all_duplicate_keys_fail_closed(self):
        raw = json.dumps(self.row)
        accepted = self.write(raw)
        # The former json.loads validator admitted the last duplicate key and
        # copied the original bytes, including the invisible first property.
        duplicate_tab = raw.replace('"tab": "home"', f'"tab": "{MARKER}", "tab": "home"')
        duplicate_event = raw.replace('"event": "actionEntry"', f'"event": "{MARKER}", "event": "actionEntry"')
        duplicate_snapshot = raw.replace('"snapshot": {', f'"snapshot": "{MARKER}", "snapshot": {{')
        escaped_duplicate = raw.replace('"tab": "home"', f'"\\u0074ab": "{MARKER}", "tab": "home"')
        for item in (duplicate_tab, duplicate_event, duplicate_snapshot, escaped_duplicate,
                     raw.replace('"ordinal": 0', '"ordinal": false'),
                     raw.replace('"ordinal": 0', '"ordinal": 0.0')):
            self.write(item)
        output = self.export()
        self.assertEqual(set(output), {accepted.name})
        data = output[accepted.name]
        self.assertNotIn(MARKER.encode(), data)
        self.assertEqual(json.loads(data), self.row)
        expected = json.dumps(self.row, sort_keys=True, separators=(",", ":"), allow_nan=False).encode() + b"\n"
        self.assertEqual(data, expected)

    def test_only_bounded_regular_allowlisted_files_with_exact_schema_are_exported(self):
        raw = json.dumps(self.row)
        accepted = self.write(raw, "pair-relaunch")
        for obj in (dict(self.row, hidden=MARKER),
                    dict(self.row, snapshot=dict(self.row["snapshot"], raw=MARKER)),
                    dict(self.row, snapshot=dict(self.row["snapshot"], rootID=MARKER)),
                    dict(self.row, snapshot=dict(self.row["snapshot"], viewportWidth=float("nan"))),
                    dict(self.row, event=MARKER),
                    dict(self.row, ordinal=1),
                    dict(self.row, snapshot=dict(self.row["snapshot"], homeDepth=False))):
            self.write(json.dumps(obj))
        self.write(raw, "unknown")
        self.path().write_bytes(b"x" * (32 * 1024 + 1))
        self.path().symlink_to(accepted)
        if hasattr(os, "mkfifo"):
            os.mkfifo(self.path())
        (self.source / "unrelated.txt").write_text(MARKER, encoding="utf-8")
        output = self.export()
        self.assertEqual(set(output), {accepted.name})
        self.assertEqual(json.loads(output[accepted.name]), self.row)

    def test_sleep_back_trace_preserves_observed_route_without_inventing_pop(self):
        def record(ordinal, event, depth, top):
            row = json.loads(json.dumps(self.row))
            row.update(ordinal=ordinal, event=event)
            row["snapshot"].update(homeDepth=depth, homeTop=top)
            row["snapshot"].pop("requested")
            return row

        before = [
            record(0, "rootConfigured", 0, "empty"),
            record(1, "homePathChanged", 1, "sleepAnalysis"),
            record(2, "barGeometry", 1, "sleepAnalysis"),
        ]
        # A failed or incomplete navigation trace is not a successful pop.
        incomplete = self.write("\n".join(map(json.dumps, before)), "sleep-back")
        after = before + [record(3, "homePathChanged", 0, "empty")]
        completed = self.write("\n".join(map(json.dumps, after)), "sleep-back")
        self.write("\n".join(map(json.dumps, before)), "sleep-back-extra")
        output = self.export()
        self.assertEqual(set(output), {incomplete.name, completed.name})
        self.assertEqual([json.loads(line) for line in output[incomplete.name].splitlines()], before)
        self.assertEqual([json.loads(line) for line in output[completed.name].splitlines()], after)

    def test_export_caps_file_count_without_changing_valid_event_values(self):
        raw = json.dumps(self.row)
        for _ in range(16):
            self.write(raw)
        output = self.export()
        self.assertEqual(len(output), 12)
        self.assertTrue(all(json.loads(value) == self.row for value in output.values()))


@unittest.skipUnless(hasattr(os, "O_NOFOLLOW") and hasattr(os, "O_DIRECTORY"),
                     "The trace copy runs only on the Unix simulator host.")
class ActivitySheetTraceExportTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.tab_source = self.root / "tab-source"
        self.tab_source.mkdir()
        self.tab_destination = self.root / "tab-destination"
        self.source = self.root / "activity-source"
        self.source.mkdir()
        self.destination = self.root / "activity-destination"
        self.row = {
            "ordinal": 0, "uptime": 12.5, "event": "history.tap.before",
            "snapshot": {
                "screenID": "00000000-0000-0000-0000-000000000001",
                "selection": "none", "pickerOpen": False, "sceneActive": True,
                "showsPrestart": True,
            },
        }

    def path(self, scenario="prestart"):
        return self.source / f"activity-sheet-{scenario}-{uuid.uuid4()}.jsonl"

    def write(self, raw, scenario="prestart"):
        path = self.path(scenario)
        path.write_text(raw + "\n", encoding="utf-8")
        return path

    def export(self):
        subprocess.run([sys.executable, "-c", EXPORTER, str(self.tab_source), str(self.tab_destination),
                        str(self.source), str(self.destination)], check=True)
        return {p.name: p.read_bytes() for p in self.destination.iterdir()} if self.destination.exists() else {}

    def test_ordered_handler_selection_and_presentation_states_survive_canonical_export(self):
        sequence = [
            self.row,
            dict(self.row, ordinal=1, event="history.tap.after", snapshot=dict(self.row["snapshot"], selection="history")),
            dict(self.row, ordinal=2, event="selection.changed", snapshot=dict(self.row["snapshot"], selection="history")),
            dict(self.row, ordinal=3, event="history.appeared", snapshot=dict(self.row["snapshot"], selection="history")),
        ]
        accepted = self.write("\n".join(json.dumps(row) for row in sequence), "populated")
        output = self.export()
        self.assertEqual(set(output), {accepted.name})
        self.assertEqual([json.loads(line) for line in output[accepted.name].splitlines()], sequence)
        expected = b"\n".join(json.dumps(row, sort_keys=True, separators=(",", ":"), allow_nan=False).encode()
                              for row in sequence) + b"\n"
        self.assertEqual(output[accepted.name], expected)

    def test_live_strain_target_done_and_presentation_evidence_survives_export(self):
        presented = dict(self.row["snapshot"], selection="strainTarget")
        dismissed = dict(self.row["snapshot"], selection="none")
        states = [
            ("screen.appeared", dismissed),
            ("selection.changed", presented),
            ("strainTarget.appeared", presented),
            ("strainTarget.done.before", presented),
            ("strainTarget.done.after", dismissed),
            ("selection.changed", dismissed),
            ("strainTarget.disappeared", dismissed),
        ]
        full = [dict(self.row, ordinal=i, event=event, snapshot=state)
                for i, (event, state) in enumerate(states)]
        # A valid but incomplete trace is evidence, not a successful dismissal.
        # Never synthesize missing after, selection or disappearance records.
        partial = full[:4]
        full_path = self.write("\n".join(json.dumps(row) for row in full), "live")
        partial_path = self.write("\n".join(json.dumps(row) for row in partial), "live")
        self.write(json.dumps(dict(self.row, event="strainTarget.done.after.extra")), "live")
        self.write(json.dumps(dict(self.row, event="strainTarget.done.before",
                                   snapshot=dict(presented, privateValue=MARKER))), "live")
        self.write(json.dumps(self.row), "live-extra")
        output = self.export()
        self.assertEqual(set(output), {full_path.name, partial_path.name})
        self.assertEqual([json.loads(line) for line in output[full_path.name].splitlines()], full)
        self.assertEqual([json.loads(line) for line in output[partial_path.name].splitlines()], partial)
        self.assertNotIn(MARKER.encode(), b"".join(output.values()))

    def test_activity_duplicate_keys_and_malformed_ordinals_fail_closed(self):
        raw = json.dumps(self.row)
        accepted = self.write(raw)
        for malformed in (
            raw.replace('"selection": "none"', f'"selection": "{MARKER}", "selection": "none"'),
            raw.replace('"selection": "none"', f'"\\u0073election": "{MARKER}", "selection": "none"'),
            raw.replace('"event": "history.tap.before"', f'"event": "{MARKER}", "event": "history.tap.before"'),
            raw.replace('"ordinal": 0', '"ordinal": false'),
            raw.replace('"ordinal": 0', '"ordinal": 0.0'),
            raw.replace('"snapshot": {', f'"snapshot": "{MARKER}", "snapshot": {{'),
        ):
            self.write(malformed)
        output = self.export()
        self.assertEqual(set(output), {accepted.name})
        self.assertEqual(json.loads(output[accepted.name]), self.row)
        self.assertNotIn(MARKER.encode(), output[accepted.name])

    def test_fixed_redacted_schema_nonfinite_and_unknown_values_fail_closed(self):
        accepted = self.write(json.dumps(self.row))
        for value in (
            dict(self.row, hidden=MARKER),
            dict(self.row, event=MARKER),
            dict(self.row, ordinal=1),
            dict(self.row, uptime=float("nan")),
            dict(self.row, uptime=-1),
            dict(self.row, snapshot=dict(self.row["snapshot"], selection=MARKER)),
            dict(self.row, snapshot=dict(self.row["snapshot"], screenID=MARKER)),
            dict(self.row, snapshot=dict(self.row["snapshot"], pickerOpen=1)),
            dict(self.row, snapshot=dict(self.row["snapshot"], sceneActive="true")),
            dict(self.row, snapshot=dict(self.row["snapshot"], payload=MARKER)),
        ):
            self.write(json.dumps(value))
        output = self.export()
        self.assertEqual(set(output), {accepted.name})
        self.assertEqual(json.loads(output[accepted.name]), self.row)
        self.assertNotIn(MARKER.encode(), output[accepted.name])

    def test_only_bounded_regular_allowlisted_files_are_exported(self):
        raw = json.dumps(self.row)
        accepted = self.write(raw)
        self.write(raw, "unknown")
        self.path().write_bytes(b"x" * (32 * 1024 + 1))
        self.path().symlink_to(accepted)
        if hasattr(os, "mkfifo"):
            os.mkfifo(self.path())
        self.write("\n".join(json.dumps(dict(self.row, ordinal=i)) for i in range(129)))
        (self.source / "unrelated.txt").write_text(MARKER, encoding="utf-8")
        (self.source / f"tab-navigation-fresh-{uuid.uuid4()}.jsonl").write_text(raw, encoding="utf-8")
        output = self.export()
        self.assertEqual(set(output), {accepted.name})

    def test_activity_capped_independently_of_existing_tab_export(self):
        for _ in range(16):
            self.write(json.dumps(self.row))
        tab = {
            "ordinal": 0, "uptime": 1.5, "event": "rootAppeared",
            "snapshot": {"rootID": "00000000-0000-0000-0000-000000000002", "tab": "home",
                         "homeDepth": 0, "homeTop": "empty", "healthDepth": 0, "moreDepth": 0},
        }
        tab_path = self.tab_source / f"tab-navigation-fresh-{uuid.uuid4()}.jsonl"
        tab_path.write_text(json.dumps(tab) + "\n", encoding="utf-8")
        output = self.export()
        self.assertEqual(len(output), 12)
        self.assertTrue(all(json.loads(value) == self.row for value in output.values()))
        exported = list(self.tab_destination.iterdir())
        self.assertEqual([file.name for file in exported], [tab_path.name])
        self.assertEqual(json.loads(exported[0].read_bytes()), tab)


if __name__ == "__main__":
    unittest.main()
