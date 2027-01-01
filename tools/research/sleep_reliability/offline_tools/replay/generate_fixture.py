#!/usr/bin/env python3
"""Generate eight explicitly synthetic, sparse scalar records for a tool smoke test."""
import argparse
import csv
from datetime import datetime
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--output", type=Path, default=Path(__file__).resolve().parent / "synthetic_context.csv")
args = parser.parse_args()
start = int(datetime.fromisoformat("2026-12-05T23:00:00+05:30").timestamp())
columns = ["unix", "record_index", "subsec_q15", "heart_rate_bpm", "rr_ms",
           "dynamic_accel_g", "gravity_x_g", "gravity_y_g", "gravity_z_g",
           "skin_temp_c", "band_state", "cardiac_flags", "hr_quality_flags",
           "signal_quality_log_variance"]
with args.output.open("w", newline="") as stream:
    writer = csv.writer(stream, lineterminator="\n")
    writer.writerow(columns)
    for index in range(8):
        writer.writerow([start + index * 1800, index + 1, 0, 55, "",
                         "0.007", 0, 0, 1, "", 2, "", "", ""])
print(f"Wrote {args.output.name}: 8 synthetic records, 30 minutes apart; no device/PSG data.")
