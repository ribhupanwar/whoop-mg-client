#!/usr/bin/env python3
"""Prepare auditable participant-disjoint folds from locally downloaded PSG labels.

This emits ground truth and split manifests, never STRAP predictions. Raw data
must be obtained separately via audit_sleep_accel.py or the official archive.
"""
import argparse
import csv
import hashlib
import json
from pathlib import Path
import random

MAPPING = {"0": "wake", "1": "light", "2": "light", "3": "deep", "4": "deep", "5": "rem", "-1": "unclassified"}


def map_stage(code):
    value = float(code)
    if not value.is_integer() or str(int(value)) not in MAPPING:
        raise ValueError(f"unmapped PSG stage {code}")
    return MAPPING[str(int(value))]


def folds(subjects, count=5, seed=515):
    ids = sorted(subjects)
    if len(ids) != len(set(ids)) or count < 3 or count > len(ids):
        raise ValueError("require unique subjects and 3 <= fold count <= subject count")
    random.Random(seed).shuffle(ids)
    groups = [ids[index::count] for index in range(count)]
    return [{"fold": i, "seed": seed, "train_subjects": sorted(set(ids) - set(groups[i]) - set(groups[(i + 1) % count])),
             "validation_subjects": sorted(groups[(i + 1) % count]), "test_subjects": sorted(groups[i])}
            for i in range(count)]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, required=True)
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--folds", type=int, default=5)
    parser.add_argument("--seed", type=int, default=515)
    parser.add_argument("--model-id", required=True, help="immutable code/model hash; use a separate manifest for each method")
    parser.add_argument("--preprocessing-id", required=True, help="immutable adapter/options hash")
    args = parser.parse_args()
    paths = {p.name.split('_')[0]: p for p in (args.cache / 'labels').glob('*_labeled_sleep.txt')}
    for manifest in folds(paths, args.folds, args.seed):
        directory = args.output_dir / f"fold_{manifest['fold']}"
        directory.mkdir(parents=True, exist_ok=True)
        manifest.update(dataset="sleep-accel/1.0.0", frozen_model_id=args.model_id, preprocessing_id=args.preprocessing_id,
                        label_mapping=MAPPING, source_label_sha256={s: hashlib.sha256(p.read_bytes()).hexdigest() for s, p in sorted(paths.items())})
        (directory / 'split.json').write_text(json.dumps(manifest, indent=2) + '\n')
        with (directory / 'truth.csv').open('w', newline='') as file:
            writer = csv.writer(file)
            writer.writerow(['subject_id', 'night_id', 'epoch_start_s', 'truth', 'quiet', 'lights_off_s'])
            for subject in manifest['test_subjects']:
                for line in paths[subject].read_text().splitlines():
                    if not line.strip():
                        continue
                    time, code = line.split()
                    stage = map_stage(code)
                    writer.writerow([subject, 'psg1', float(time), stage, '', ''])
    print(f"Prepared {len(paths)} participants into {args.folds} frozen outer folds; no predictions generated")


if __name__ == '__main__':
    main()
