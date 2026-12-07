#!/usr/bin/env python3
"""Read a small prefix of one public motion file; do not infer full-night quality."""
import argparse
import hashlib
import json
from pathlib import Path
import statistics
import urllib.request


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--subject', default='1066528')
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    if not args.subject.isdigit():
        parser.error('subject must be the numeric public identifier')
    url = f'https://physionet.org/files/sleep-accel/1.0.0/motion/{args.subject}_acceleration.txt'
    with urllib.request.urlopen(url, timeout=30) as response:
        data = response.read(65536)
    rows = [list(map(float, line.replace(b',', b' ').split())) for line in data.splitlines()[:-1]]
    intervals = [b[0] - a[0] for a, b in zip(rows, rows[1:])]
    median_interval = statistics.median(intervals)
    report = {'source_url': url, 'scope': 'first 65536 bytes only, not full recording',
              'received_prefix_bytes': len(data), 'sha256_prefix': hashlib.sha256(data).hexdigest(),
              'complete_rows': len(rows), 'columns': sorted(set(map(len, rows))),
              'median_timestamp_interval_s': median_interval,
              'estimated_median_cadence_hz': 1 / median_interval,
              'first_timestamp_s': rows[0][0], 'last_timestamp_s': rows[-1][0]}
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, indent=2, allow_nan=False) + '\n')
    print(json.dumps(report, indent=2))


if __name__ == '__main__':
    main()
