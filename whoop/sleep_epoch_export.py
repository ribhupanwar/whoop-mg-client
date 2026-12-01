"""Prepare private STRAP 30-second observations for paired staging research.

Independent reference CSV is optional; missing labels remain empty. The raw
export does not establish temperature calibration or optical breath quality.
Never infer reference stages from STRAP labels or nightly stage totals.
"""
import argparse
import csv
import json
import math
from collections import Counter, defaultdict
from statistics import median

STAGES = {"wake": "awake", "awake": "awake", "light": "light",
          "deep": "deep", "rem": "rem"}
FIELDS = ("night", "epoch_unix", "reference_stage", "baseline_stage",
          "hr", "rmssd", "motion", "band_asleep_fraction", "resp_rate",
          "breath_rmssd", "pulse_amplitude_cv", "skin_temp_c",
          "skin_temp_valid", "profile_eligible", "observed_seconds")


def number(raw, low, high):
    try:
        v = float(raw)
    except (TypeError, ValueError):
        return None
    return v if math.isfinite(v) and low <= v <= high else None


def beats(row):
    return [int(v) for v in (row.get("rr_ms") or "").split("|")
            if v.isdigit() and 300 <= int(v) <= 2000]


def rr_rmssd(rows):
    # Keep only consecutive measured seconds, and reset on empty/invalid
    # beat records. Do not make an NN pair over a telemetry gap.
    pairs, previous, last = [], None, None
    for ts, row in rows:
        rr = beats(row)
        if last is None or ts != last + 1:
            previous = None
        if not rr or sum(rr) > 2200:
            previous = None
        else:
            for v in rr:
                if previous is not None and abs(v-previous) <= .2 * previous:
                    pairs.append((v-previous)**2)
                previous = v
        last = ts
    return math.sqrt(sum(pairs)/len(pairs)) if len(pairs) >= 12 else None


def prepare(raw, night, reference=None):
    reference = reference or {}
    groups = defaultdict(list)
    seen = set()
    for row in raw:
        ts = int(row["unix"])
        if ts in seen:
            raise ValueError("duplicate second: canonicalize replay before export")
        seen.add(ts)
        if row.get("wearing") != "1" or number(row.get("heart_rate_bpm"), 35, 220) is None:
            continue
        groups[ts//30*30].append((ts, row))
    for ts, records in sorted(groups.items()):
        records.sort(key=lambda r:r[0])
        rows = [r for _,r in records]
        coverage = len(rows)
        hr = [float(r["heart_rate_bpm"]) for r in rows]
        motion = [v for r in rows if (v:=number(r.get("dynamic_accel_g"),0,16)) is not None]
        temp = [v for r in rows if (v:=number(r.get("skin_temp_c"),15,45)) is not None]
        states = [r["band_state"] for r in rows if r.get("band_state") in ("0","1","2","3")]
        labels = Counter(STAGES[r["estimated_stage"]] for r in rows if r.get("estimated_stage") in STAGES)
        top = labels.most_common(1)
        baseline = top[0][0] if top and top[0][1] >= 16 and coverage >= 24 else ""
        # The device temperature is available for inspection, not qualified as
        # a classifier feature by the generic CSV exporter.
        yield dict(night=night, epoch_unix=ts, reference_stage=reference.get(ts,""),
                   baseline_stage=baseline, hr=median(hr) if coverage>=24 else None,
                   rmssd=rr_rmssd(records) if coverage>=24 else None,
                   motion=median(motion) if len(motion)>=24 else None,
                   band_asleep_fraction=states.count("2")/len(states) if len(states)>=24 else None,
                   skin_temp_c=median(temp) if len(temp)>=24 else None,
                   skin_temp_valid="0", profile_eligible="0", observed_seconds=coverage)


def read_reference(path):
    with open(path,newline="",encoding="utf-8") as f:
        result = {}
        for row in csv.DictReader(f):
            ts = int(row["epoch_unix"])
            stage = row["reference_stage"].strip().lower()
            if ts%30 or ts in result or stage not in ("awake","light","deep","rem"):
                raise ValueError("invalid or duplicate independent reference epoch")
            result[ts] = stage
        return result


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("capture")
    p.add_argument("output")
    p.add_argument("--night",required=True)
    p.add_argument("--reference")
    args=p.parse_args()
    reference=read_reference(args.reference) if args.reference else {}
    with open(args.capture,newline="",encoding="utf-8") as f:
        rows=list(prepare(csv.DictReader(f),args.night,reference))
    with open(args.output,"x",newline="",encoding="utf-8") as f:
        writer=csv.DictWriter(f,fieldnames=FIELDS)
        writer.writeheader()
        writer.writerows(rows)
    print(json.dumps({"epochs":len(rows),"qualified_hr":sum(r["hr"] is not None for r in rows),
                      "baseline_labels":sum(bool(r["baseline_stage"]) for r in rows),
                      "reference_labels":sum(bool(r["reference_stage"]) for r in rows),
                      "paired_labels":sum(bool(r["reference_stage"] and r["baseline_stage"]) for r in rows)}))


if __name__=="__main__":
    main()
