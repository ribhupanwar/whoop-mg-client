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

    def test_export_caps_file_count_without_changing_valid_event_values(self):
        raw = json.dumps(self.row)
        for _ in range(16):
            self.write(raw)
        output = self.export()
        self.assertEqual(len(output), 12)
        self.assertTrue(all(json.loads(value) == self.row for value in output.values()))


if __name__ == "__main__":
    unittest.main()
