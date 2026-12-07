"""Context CSV compatibility without changing canonical physiological math."""
import csv
import datetime as dt
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


TOOL = Path(__file__).parents[1] / 'tools' / 'analyze_sleep_export.py'
spec = importlib.util.spec_from_file_location('sleep_context_audit', TOOL)
audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(audit)


class SleepExportContextTests(unittest.TestCase):
    start = 1_800_000_000
    end = start + 600

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix='strap-context-test-')
        self.addCleanup(self.directory.cleanup)
        self.path = Path(self.directory.name) / 'context.csv'

    def record(self, unix, **changes):
        inside = self.start <= unix < self.end
        result = dict(window_start_unix=self.start, window_end_unix=self.end,
                      algorithm_version=15, unix=unix,
                      heart_rate_bpm=60 if inside else 40 if unix < self.start else 190,
                      rr_ms='800|828' if inside else '1000|1000',
                      dynamic_accel_g='0.01', estimated_stage='light' if inside else '',
                      band_state='1', hr_quality_flags='')
        result.update(changes)
        return result

    def write(self, records):
        with self.path.open('w', newline='') as handle:
            writer = csv.DictWriter(handle, fieldnames=self.record(self.start).keys())
            writer.writeheader()
            writer.writerows(records)
        return self.path

    def context_records(self):
        # Two widely separated observations on each side are four observed
        # seconds, not 600 seconds of continuous surrounding coverage.
        return [self.record(second) for second in
                [self.start - 300, self.start - 1, *range(self.start, self.end),
                 self.end, self.end + 299]]

    def run_cli(self, *args):
        return subprocess.run([sys.executable, str(TOOL), str(self.path),
                               '--timezone', 'UTC', *args], capture_output=True, text=True)

    def test_context_requires_explicit_opt_in_for_loader_and_cli(self):
        self.write(self.context_records())
        with self.assertRaisesRegex(ValueError, 'outside the declared half-open window'):
            audit.load(self.path)
        strict = self.run_cli()
        self.assertNotEqual(strict.returncode, 0)
        self.assertIn('outside the declared half-open window', strict.stderr)
        rows, start, end, version, _ = audit.load(self.path, allow_context=True)
        self.assertEqual((len(rows), start, end, version), (604, self.start, self.end, 15))

    def test_context_does_not_change_canonical_hr_hrv_stage_or_missing_metrics(self):
        self.write(self.context_records())
        all_rows, start, end, _, _ = audit.load(self.path, allow_context=True)
        with_context = audit.audit(all_rows, start, end, 'UTC')
        self.write([self.record(second) for second in range(self.start, self.end)])
        canonical, _, _, _, _ = audit.load(self.path)
        self.assertEqual(with_context, audit.audit(canonical, start, end, 'UTC'))
        self.assertEqual(with_context['observed_seconds'], 600)
        self.assertEqual(with_context['hr_mean_bpm'], 60)
        self.assertEqual(with_context['longest_usable_quiet_hrv']['rmssd_ms'], 28)
        self.assertEqual(with_context['stored_stage_observed_seconds'], {'light': 600})

    def test_cli_reports_observation_counts_and_uses_available_reference_context(self):
        self.write(self.context_records())
        def instant(second):
            return dt.datetime.fromtimestamp(second, dt.timezone.utc).isoformat()
        run = self.run_cli('--allow-context', '--reference-start', instant(self.start - 300),
                           '--reference-end', instant(self.end + 300))
        self.assertEqual(run.returncode, 0, run.stderr)
        result = json.loads(run.stdout)
        self.assertEqual(result['context_observations'], {
            'observed_prefix_seconds': 2, 'observed_tail_seconds': 2})
        self.assertEqual(result['exported_window']['observed_seconds'], 600)
        self.assertEqual(result['exported_window']['missing_seconds'], 0)
        reference = result['reference_window_available_data_only']
        self.assertEqual(reference['expected_seconds'], 1200)
        self.assertEqual(reference['observed_seconds'], 604)
        self.assertEqual(reference['missing_seconds'], 596)
        self.assertEqual([gap['seconds'] for gap in reference['missing_intervals']], [298, 298])
        self.assertEqual(reference['stored_stage_observed_seconds'], {'unclassified': 4, 'light': 600})
        self.assertEqual(result['intersection'], result['exported_window'])
        self.assertFalse(reference['stages_reestimated'])

    def test_context_cannot_supply_sleep_stage_labels(self):
        for second in (self.start - 1, self.end):
            for stage in ('awake', 'light', 'rem', ' '):
                with self.subTest(second=second, stage=stage):
                    self.write([self.record(second, estimated_stage=stage), self.record(self.start)])
                    with self.assertRaisesRegex(ValueError, 'Context rows must have blank estimated_stage'):
                        audit.load(self.path, allow_context=True)

    def test_duplicate_context_or_canonical_seconds_remain_rejected(self):
        for second in (self.start - 1, self.start, self.end):
            with self.subTest(second=second):
                self.write([self.record(second), self.record(second)])
                with self.assertRaisesRegex(ValueError, 'Duplicate seconds'):
                    audit.load(self.path, allow_context=True)

    def test_mixed_windows_versions_and_empty_or_reversed_bounds_remain_rejected(self):
        for change in ({'window_start_unix': self.start - 1},
                       {'window_end_unix': self.end + 1}, {'algorithm_version': 14}):
            with self.subTest(change=change):
                self.write([self.record(self.start), self.record(self.start + 1, **change)])
                with self.assertRaisesRegex(ValueError, 'one non-empty exported window and algorithm version'):
                    audit.load(self.path, allow_context=True)
        for end in (self.start, self.start - 1):
            with self.subTest(end=end):
                self.write([self.record(self.start, window_end_unix=end)])
                with self.assertRaisesRegex(ValueError, 'outside the declared half-open window'):
                    audit.load(self.path, allow_context=True)
        self.write([])
        with self.assertRaisesRegex(ValueError, 'one non-empty exported window and algorithm version'):
            audit.load(self.path, allow_context=True)

    def test_context_only_input_does_not_invent_canonical_coverage(self):
        self.write([self.record(self.start - 1), self.record(self.end)])
        run = self.run_cli('--allow-context')
        self.assertEqual(run.returncode, 0, run.stderr)
        canonical = json.loads(run.stdout)['exported_window']
        self.assertEqual(canonical['observed_seconds'], 0)
        self.assertEqual(canonical['missing_seconds'], 600)
        self.assertEqual(canonical['stored_stage_observed_seconds'], {})
        self.assertIsNone(canonical['hr_mean_bpm'])
        self.assertIsNone(canonical['longest_usable_quiet_hrv'])

    def test_strict_canonical_cli_schema_and_values_remain_unchanged(self):
        self.write([self.record(self.start)])
        strict = self.run_cli()
        allowed = self.run_cli('--allow-context')
        self.assertEqual(strict.returncode, 0, strict.stderr)
        self.assertEqual(allowed.returncode, 0, allowed.stderr)
        original = json.loads(strict.stdout)
        explicit = json.loads(allowed.stdout)
        self.assertNotIn('context_observations', original)
        self.assertEqual(explicit.pop('context_observations'), {
            'observed_prefix_seconds': 0, 'observed_tail_seconds': 0})
        self.assertEqual(original, explicit)


if __name__ == '__main__':
    unittest.main()
