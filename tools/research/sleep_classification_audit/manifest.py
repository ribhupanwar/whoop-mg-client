#!/usr/bin/env python3
"""Generate or verify the SHA-256 inventory of this audit's owned deliverables."""
from __future__ import annotations
import argparse
import hashlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
MANIFEST = Path(__file__).resolve().with_name('MANIFEST_SHA256.txt')
FILES = [
    'STRAP_MASTER_MEMORY.md',
    'docs/handoff/SLEEP_CLASSIFICATION_CORRECTNESS_HANDOFF.md',
    'docs/handoff/INDEPENDENT_RELIABILITY_REVIEW.md',
    'docs/research/SLEEP_SOURCE_AUDIT.md',
    'docs/research/SLEEP_PYTHON_SWIFT_PARITY.md',
    'docs/research/SLEEP_MATHEMATICAL_EXPERIMENTS.md',
    'docs/research/SLEEP_PSG_VALIDATION.md',
    'docs/research/SLEEP_FRAGMENT_ADMISSION.md',
    'docs/research/SLEEP_CACHE_INVALIDATION.md',
    'docs/research/STRAP_SLEEP_RELIABILITY_AUDIT.md',
    'docs/research/STRAP_SIGNAL_AVAILABILITY_AUDIT.md',
    'docs/research/STRAP_CAPTURE_EVIDENCE_REQUIREMENTS.md',
    'ios/Strap/Analysis/SleepStager.swift',
    'ios/Strap/Analysis/SleepStagerReplay.swift',
    'ios/StrapTests/SleepClassificationCorrectnessTests.swift',
    'whoop/sleep_stage.py',
    'tests/test_sleep_classification_correctness.py',
    'tests/test_sleep_morning_championship.py',
    'tests/test_psg_evaluation.py',
    'tools/test_sleep_classification.py',
    'tools/replay_staging_v2.sh',
    'tools/research/sleep_reliability_probe.py',
    'tools/research/sleep_reliability_before.json',
    'tools/research/respiration_reason_before.txt',
    'tools/research/respiration_reason_after.txt',
    'tools/research/respiration_reason_before_manifest.json',
    'tools/research/respiration_reason_after_manifest.json',
]
DIRECTORIES = [
    'tools/research/sleep_classification_audit',
    'tools/research/sleep_classification_native',
    'tools/research/psg_validation',
    'tools/research/reliability_handoff',
    'tools/research/signal_availability',
]


def inventory():
    paths = {ROOT / name for name in FILES}
    for name in DIRECTORIES:
        paths.update(path for path in (ROOT / name).rglob('*')
                     if path.is_file() and '__pycache__' not in path.parts)
    paths.discard(MANIFEST)
    return sorted(paths)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', action='store_true')
    args = parser.parse_args()
    lines = [f'{hashlib.sha256(path.read_bytes()).hexdigest()}  {path.relative_to(ROOT)}'
             for path in inventory()]
    expected = '\n'.join(lines) + '\n'
    if args.check:
        valid = MANIFEST.read_text() == expected
        print(f'{len(lines)} deliverable hashes: ' + ('PASS' if valid else 'FAIL'))
        return 0 if valid else 1
    MANIFEST.write_text(expected)
    print(f'Wrote {len(lines)} deliverable hashes')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
