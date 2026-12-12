#!/usr/bin/env python3
"""Reproduce context opt-in behavior using a supplied synthetic CSV, never BLE."""
import argparse
import ast
import datetime as dt
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repo', type=Path, required=True)
    parser.add_argument('--output-dir', type=Path, required=True)
    parser.add_argument('--baseline-ref', default='8d226f5c7a53ac6d262edb821a5755a4a39b8e09')
    args = parser.parse_args()
    repo, out = args.repo.resolve(), args.output_dir.resolve()
    out.mkdir(parents=True, exist_ok=True)
    relative = 'tools/analyze_sleep_export.py'
    current = repo / relative
    fixture = repo / 'tools/research/sleep_reliability/offline_tools/synthetic-context.csv'
    baseline_commit = subprocess.check_output(
        ['git', '-C', str(repo), 'rev-parse', args.baseline_ref + '^{commit}'], text=True).strip()
    baseline = subprocess.check_output(['git', '-C', str(repo), 'show', f'{baseline_commit}:{relative}'])
    source = current.read_bytes()
    records = []

    def execute(label, tool, extra):
        command = [sys.executable, str(tool), str(fixture), '--timezone', 'UTC', *extra]
        result = subprocess.run(command, capture_output=True, text=True)
        (out / (label + '.stdout.log')).write_text(result.stdout)
        (out / (label + '.stderr.log')).write_text(result.stderr)
        records.append({'label': label, 'command': command, 'exit_code': result.returncode})
        return result

    with tempfile.TemporaryDirectory(prefix='strap-context-baseline-') as directory:
        original = Path(directory) / 'analyze_sleep_export.py'
        original.write_bytes(baseline)
        before = execute('context-baseline-strict', original, [])
        strict = execute('context-current-strict', current, [])
        instant = lambda second: dt.datetime.fromtimestamp(second, dt.timezone.utc).isoformat()
        allowed = execute('context-current-allowed', current, [
            '--allow-context', '--reference-start', instant(1_799_999_700),
            '--reference-end', instant(1_800_000_900)])

    message = 'CSV rows fall outside the declared half-open window'
    assert before.returncode != 0 and message in before.stderr
    assert strict.returncode != 0 and message in strict.stderr
    assert allowed.returncode == 0, allowed.stderr
    report = json.loads(allowed.stdout)
    assert report['context_observations'] == {'observed_prefix_seconds': 2, 'observed_tail_seconds': 2}
    assert report['exported_window']['observed_seconds'] == 600
    assert report['exported_window']['missing_seconds'] == 0
    assert report['reference_window_available_data_only']['observed_seconds'] == 604
    assert report['reference_window_available_data_only']['missing_seconds'] == 596
    (out / 'context-current-allowed.json').write_text(json.dumps(report, indent=2) + '\n')

    def functions(raw):
        return {node.name: ast.dump(node, include_attributes=False) for node in ast.parse(raw).body
                if isinstance(node, ast.FunctionDef)}
    old_functions, new_functions = functions(baseline), functions(source)
    unchanged = {name: old_functions[name] == new_functions[name]
                 for name in ('contiguous', 'rmssd', 'audit')}
    assert all(unchanged.values()), 'Physiological/window-audit function changed'
    manifest = {
        'evidence': 'Synthetic CSV only; offline Python CLI comparison; no app, hardware, or PSG execution',
        'baseline_ref': args.baseline_ref, 'baseline_commit': baseline_commit,
        'baseline_source_sha256': hashlib.sha256(baseline).hexdigest(),
        'current_source_sha256': hashlib.sha256(source).hexdigest(),
        'fixture_sha256': hashlib.sha256(fixture.read_bytes()).hexdigest(),
        'runner_sha256': hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
        'python_version': sys.version, 'commands': records,
        'unchanged_function_ast': unchanged, 'checks_passed': True,
    }
    (out / 'context-reproduction.manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
    print(json.dumps({'checks_passed': True, 'context_observations': report['context_observations'],
                      'canonical_observed_seconds': 600, 'reference_observed_seconds': 604,
                      'reference_missing_seconds': 596, 'unchanged_function_ast': unchanged}, indent=2))


if __name__ == '__main__':
    main()
