#!/usr/bin/env python3
"""Execute the shipped Swift replay shell script on a deterministic synthetic CSV.

An optional source ref is extracted into a disposable directory, never checked
out over the working tree. No hardware input or staging-accuracy claim is made.
"""
from __future__ import annotations
import argparse
import csv
import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[3]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source-ref')
    parser.add_argument('--output-prefix', type=Path,
                        default=Path(__file__).parent / 'results/replay_smoke')
    args = parser.parse_args()
    args.output_prefix.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='strap-replay-smoke-') as directory:
        temp = Path(directory)
        source = ROOT
        if args.source_ref:
            source = temp / 'source'
            source.mkdir()
            archive = subprocess.check_output(['git', 'archive', args.source_ref], cwd=ROOT)
            with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
                tar.extractall(source, filter='data')
        capture = temp / 'synthetic.csv'
        start, duration = 1_800_000_007, 907
        columns = ['unix', 'record_index', 'subsec_q15', 'heart_rate_bpm',
                   'rr_ms', 'dynamic_accel_g', 'gravity_x_g', 'gravity_y_g',
                   'gravity_z_g', 'band_state', 'window_start_unix', 'window_end_unix']
        with capture.open('w', newline='') as handle:
            writer = csv.writer(handle, lineterminator='\n')
            writer.writerow(columns)
            for i in range(duration):
                writer.writerow([start+i, i, 0, 60, '1000', 0.007,
                                 0, 0, 1, 2, start, start+duration])
        output = temp / 'output'
        env = dict(os.environ, TZ='UTC')
        result = subprocess.run(['bash', 'tools/replay_staging_v2.sh', str(capture), str(output)],
                                cwd=source, env=env, capture_output=True, text=True)
        log = result.stdout + result.stderr
        Path(str(args.output_prefix) + '.txt').write_text(log)
        records = {path.name: path.read_text() for path in sorted(output.glob('*.csv'))}
        Path(str(args.output_prefix) + '_traces.json.gz').write_bytes(
            gzip.compress((json.dumps(records, indent=2) + '\n').encode(), mtime=0))
        summary = records.get('summary.csv')
        if summary is not None:
            Path(str(args.output_prefix) + '_summary.csv').write_text(summary)
        metadata = {
            'synthetic_only': True, 'source_ref': args.source_ref or 'working_tree',
            'source_script_sha256': hashlib.sha256((source/'tools/replay_staging_v2.sh').read_bytes()).hexdigest(),
            'input_sha256': hashlib.sha256(capture.read_bytes()).hexdigest(),
            'start_unix': start, 'duration_seconds': duration, 'input_samples': duration,
            'timezone': 'UTC', 'exit_code': result.returncode,
            'defaults_reproduce_v1': 'defaults_reproduce_v1=true' in result.stdout,
            'conservation_ok_all': 'conservation_ok_all=true' in result.stdout,
            'csv_outputs': sorted(records),
        }
        Path(str(args.output_prefix) + '.json').write_text(json.dumps(metadata, indent=2) + '\n')
        print(json.dumps(metadata, indent=2))
        return result.returncode or (0 if metadata['defaults_reproduce_v1'] and metadata['conservation_ok_all'] else 1)


if __name__ == '__main__':
    raise SystemExit(main())
