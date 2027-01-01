"""Offline, paired Stage E sensitivity audit on MM-Fit's existing CAL people.

Run with python -m tools.research.titan_stage_e_rate_audit MMFIT_DIR.
Uses real native samples in order, no interpolation. The three nominal input
rates probe the production counter, which itself reduces 100 Hz to 50 Hz.
"""
import argparse
import csv
import json
from pathlib import Path
from time import process_time

import numpy as np

from tools.mmfit_intake import CAL, development
from whoop.titan_activity_intelligence import count_reps_physics_v2


def paired_sets(root):
    for workout, person in sorted(development().items()):
        if person not in CAL:
            continue
        folder = root / workout
        acc, gyro = (np.load(folder / f"{workout}_sw_r_{sensor}.npy", allow_pickle=False)
                     for sensor in ("acc", "gyr"))
        if len(acc) != len(gyro):
            raise ValueError(f"Unpaired streams in {workout}")
        with (folder / f"{workout}_labels.csv").open(encoding="utf-8", newline="") as stream:
            for left, right, reps, hint in csv.reader(stream):
                lo = np.searchsorted(acc[:, 0], int(left))
                hi = np.searchsorted(acc[:, 0], int(right), side="right")
                if (hi - lo < 150 or acc[lo, 0] != int(left) or acc[hi - 1, 0] != int(right)
                        or any(np.diff(x[lo:hi, 1]).max() > 100 for x in (acc, gyro))):
                    continue
                # Use the same whole four-sample groups in every arm.
                hi -= (hi - lo) % 4
                a, g = acc[lo:hi], gyro[lo:hi]
                if len(a) < 150 or np.max(np.abs(a[:, 1] - g[:, 1])) > 10:
                    continue
                wave = np.column_stack((a[:, 2:5] / 9.80665, np.rad2deg(g[:, 2:5])))
                if np.isfinite(wave).all():
                    yield wave, int(reps), hint, (len(a) - 1) * 1000 / (a[-1, 1] - a[0, 1])


def audit(root):
    sets = list(paired_sets(root))
    if not sets:
        raise ValueError("No paired CAL sets")
    results = {"sets": len(sets), "median_native_hz": float(np.median([s[3] for s in sets]))}
    for hz in (25, 50, 100):
        errors = []
        start = process_time()
        for wave, reps, hint, _ in sets:
            axes = wave.reshape(-1, 100 // hz, 6).mean(axis=1).T.tolist()
            count, _ = count_reps_physics_v2(*axes, hz=hz, exercise_hint=hint)
            errors.append(abs(count - reps))
        results[str(hz)] = dict(cpu_seconds=round(process_time() - start, 3),
                                mae=sum(errors) / len(errors), exact=errors.count(0),
                                within_one=sum(e <= 1 for e in errors))

    # Fault injection only. Removing a gyro suffix cannot make the remaining
    # prefix a complete lower-rate recording. Compare the entire result.
    mismatches = 0
    for wave, _, hint, _ in sets:
        axes = wave.T.tolist()
        partial = [axis[:len(wave) // 2] for axis in axes[3:]]
        reference = count_reps_physics_v2(*axes[:3], hz=100, exercise_hint=hint)
        fault = count_reps_physics_v2(*axes[:3], *partial, hz=100, exercise_hint=hint)
        mismatches += fault != reference
    results["short_gyro_disagreements"] = mismatches
    return results


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    print(json.dumps(audit(parser.parse_args().root), indent=2))
