#!/usr/bin/env python3
"""Compare separately executed native V1 probes, including every old trace field.

New diagnostic fields are reported separately; missing old fields fail comparison.
This checks these fixtures, not all possible inputs or clinical accuracy.
"""
from __future__ import annotations

import argparse
import gzip
import hashlib
import json
from pathlib import Path


def read(path: Path):
    data = path.read_bytes()
    if path.suffix == '.gz':
        data = gzip.decompress(data)
    return json.loads(data), hashlib.sha256(data).hexdigest()


def compare(reference, current):
    before = {case['name']: case for case in reference['cases']}
    after = {case['name']: case for case in current['cases']}
    if len(before) != len(reference['cases']) or len(after) != len(current['cases']):
        raise ValueError('Duplicate native case names')
    if before.keys() != after.keys():
        raise ValueError('Native case sets differ')
    results = []
    for name, old in before.items():
        new = after[name]
        missing, differing, added = set(), set(), set()
        for a, b in zip(old['trace'], new['trace']):
            missing.update(a.keys() - b.keys())
            added.update(b.keys() - a.keys())
            differing.update(key for key in a.keys() & b.keys() if a[key] != b[key])
        rows_equal = len(old['trace']) == len(new['trace'])
        results.append({
            'case': name,
            'staging_exact_equal': old['staging'] == new['staging'],
            'trace_rows_equal': rows_equal,
            'reference_trace_fields_exact_equal': rows_equal and not missing and not differing,
            'missing_reference_fields': sorted(missing),
            'differing_fields': sorted(differing),
            'added_diagnostic_fields': sorted(added),
        })
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reference', type=Path, required=True)
    parser.add_argument('--current', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    reference, ref_hash = read(args.reference)
    current, current_hash = read(args.current)
    cases = compare(reference, current)
    passed = all(c['staging_exact_equal'] and c['reference_trace_fields_exact_equal'] for c in cases)
    result = {'reference_commit': 'c9ebda6626ad8a70894ae9a84acac088692b3539',
              'reference_uncompressed_sha256': ref_hash,
              'current_uncompressed_sha256': current_hash,
              'all_cases_pass': passed, 'case_count': len(cases), 'cases': cases}
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps({'all_cases_pass': passed, 'case_count': len(cases)}))
    return 0 if passed else 1


if __name__ == '__main__':
    raise SystemExit(main())
