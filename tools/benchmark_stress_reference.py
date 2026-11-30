"""Offline Atria-v4-inspired stress scoring on STRAP V3 common evidence.

No network, credentials, or score substitution. Totem's projected timeline is
30-minute reference, not raw minute ground truth. Inputs stay on the user's PC.
"""
import argparse
import csv
import json
import math
from datetime import datetime
from statistics import median, mean


def finite(x):
    return isinstance(x, (float, int)) and not isinstance(x, bool) and math.isfinite(x)


def quantile(xs, p):
    ys = sorted(xs)
    if not ys or not all(finite(y) for y in ys):
        raise ValueError("invalid reference distribution")
    i = (len(ys) - 1) * p
    k = int(i)
    return ys[k] + (ys[min(k + 1, len(ys) - 1)] - ys[k]) * (i - k)


def clamp(x):
    return min(1., max(0., x))


def sigmoid(x):
    return 1 / (1 + math.exp(-max(-700., min(700., x))))


def atria_candidate(point, reference, rhr, max_hr):
    """Published v4 scoring math adapted to common V3 window summaries.

    Atria's native calibration uses its own quiet-awake HR histogram and daily
    log-RMSSD baseline; these inputs instead use STRAP's past-only window
    distribution. V3 median HR is not Atria's mean HR. Motion intensity below
    is a declared adapter, not Atria's native motion classifier.
    """
    hr, rr, motion = point.get("hr"), point.get("rmssd"), point.get("motionG")
    if not finite(hr) or not 35 <= hr <= 220 or not finite(motion) or not 0 <= motion <= .30:
        return None
    h = clamp((hr - rhr) / (max_hr - rhr))
    calm, high = (quantile(reference["hr"], p) for p in (.70, .96))
    if high > calm > rhr:
        h_term = sigmoid(math.log(2) * (hr - (calm + high) / 2) / max(4, (high - calm) / 2))
    else:
        h_term = sigmoid(8 * (h - .25))
    t = clamp((h - .05) / .30)
    w = .5 + .5 * (1 - t*t*(3 - 2*t))
    if finite(rr) and rr > 0:
        logs = reference["lnRMSSD"]
        center = median(logs)
        scale = max(.15, 1.4826 * median(abs(v - center) for v in logs))
        v_term = sigmoid(1.3 * (center - math.log(rr)) / scale)
        raw = w*h_term + (1-w)*v_term
    else:
        raw = h_term
    # STRAP adapter: no attenuation below quiet threshold; capped at 35%.
    intensity = clamp((motion - .10) / .20)
    return min(3., max(0., 3 * raw * (1 - .35 * intensity)))


def report_candidates(report, rhr, max_hr):
    if not (finite(rhr) and finite(max_hr) and 30 <= rhr < max_hr <= 240):
        raise ValueError("supply valid resting and maximum HR")
    ref = report.get("reference")
    if not isinstance(ref, dict) or ref.get("days", 0) < 3:
        raise ValueError("no qualified prior V3 calibration")
    for key in ("hr", "lnRMSSD"):
        if len(ref.get(key, [])) < 18 or not all(finite(x) for x in ref[key]):
            raise ValueError("insufficient calibration distribution")
    cutoff = ref.get("endUnix")
    if not isinstance(cutoff, int):
        raise ValueError("missing calibration timestamp")
    result = {}
    prior = None
    for p in sorted(report.get("points", []), key=lambda x: x["unix"]):
        ts = p["unix"]
        if not isinstance(ts, int) or ts <= cutoff or ts - cutoff > 2*86400:
            raise ValueError("point outside past-only reference horizon")
        if ts % 60 or ts in result:
            raise ValueError("duplicate or non-minute historical point")
        if p.get("source") != "Historical V18":
            continue
        a = atria_candidate(p, ref, rhr, max_hr)
        v = p.get("index")
        if a is None or not finite(v) or not 0 <= v <= 3:
            prior = None
            continue
        if prior is not None and 0 < ts - prior[0] <= 90:
            alpha = 1 - math.exp(-math.log(2) * (ts - prior[0]) / 180)
            a = prior[1] + alpha*(a-prior[1])
        result[ts] = {"v3": v, "atria_v4_adapter": a}
        prior = (ts, a)
    return result


def reference_bins(payload):
    """Accept a Totem projected timeline, or explicit offset-resolved bins.

    The latter can represent minute reference only if it really was collected
    at that resolution. No interpolation, timezone inference or resampling
    from coarse reference to minute labels.
    """
    if isinstance(payload, dict) and "timeline" in payload:
        t = payload["timeline"]
        dt = datetime.fromisoformat(t["start"].replace("Z", "+00:00"))
        if dt.utcoffset() is None:
            raise ValueError("timezone offset required")
        step = t["step_min"]
        if not isinstance(step, int) or isinstance(step, bool) or not 1 <= step <= 60:
            raise ValueError("invalid timeline cadence")
        # Totem's buckets are sample averages; unknown within-bin coverage.
        # Do not infer minute resolution from a 30-minute projection.
        if step != 30:
            raise ValueError("pinned Totem projection uses 30-minute bins")
        start = int(dt.timestamp())
        rows = [{"start_unix": start + i*step*60,
                 "end_unix": start + (i+1)*step*60, "score": v}
                for i, v in enumerate(t["levels"]) if v is not None]
    elif isinstance(payload, list):
        rows = payload
    else:
        raise ValueError("expected timeline object or explicit reference bins")
    rows = sorted(rows, key=lambda x: x["start_unix"])
    last_end = None
    for row in rows:
        a,b,v = row["start_unix"],row["end_unix"],row["score"]
        if (not isinstance(a,int) or not isinstance(b,int) or a % 60 or b % 60
                or not 60 <= b-a <= 3600 or not finite(v) or not 0 <= v <= 3
                or (last_end is not None and a < last_end)):
            raise ValueError("invalid or overlapping reference bins")
        last_end = b
    if len({x["end_unix"]-x["start_unix"] for x in rows}) > 1:
        raise ValueError("mixed reference resolution; compare separately")
    return rows


def compare(candidates, bins, min_coverage=.8):
    if not finite(min_coverage) or not 0 < min_coverage <= 1:
        raise ValueError("invalid coverage")
    matched = []
    for b in bins:
        a,z = b["start_unix"],b["end_unix"]
        # STRAP V3 timestamps mark window END, WHOOP reference bins use
        # labelled clock times. Match those timestamp labels without shifting.
        points = [candidates[t] for t in range(a,z,60) if t in candidates]
        coverage = len(points) / ((z-a)/60)
        if not points or coverage < min_coverage:
            continue
        matched.append(dict(start_unix=a,end_unix=z,reference=b["score"],
                            coverage=coverage,v3=mean(p["v3"] for p in points),
                            atria_v4_adapter=mean(p["atria_v4_adapter"] for p in points)))
    def stats(name):
        errors = [p[name]-p["reference"] for p in matched]
        return {"mae":mean(abs(e) for e in errors),"bias":mean(errors),
                "rmse":math.sqrt(mean(e*e for e in errors))} if errors else None
    return matched, {"matched_bins":len(matched),"reference_bins":len(bins),
                     "resolution_seconds":bins[0]["end_unix"]-bins[0]["start_unix"] if bins else None,
                     "v3":stats("v3"),"atria_v4_adapter":stats("atria_v4_adapter"),
                     "warning":"Reference coverage inside each bucket may be unknown; not clinical validation."}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--strap-report", required=True)
    p.add_argument("--reference", required=True)
    p.add_argument("--rhr", required=True, type=float)
    p.add_argument("--max-hr", required=True, type=float)
    p.add_argument("--output", required=True)
    args = p.parse_args()
    with open(args.strap_report, encoding="utf-8") as f:
        report = json.load(f)
    report = report.get("stressEngineV3", report)
    with open(args.reference, encoding="utf-8") as f:
        bins = reference_bins(json.load(f))
    rows, metrics = compare(report_candidates(report,args.rhr,args.max_hr), bins)
    with open(args.output,"w",newline="",encoding="utf-8") as f:
        writer=csv.DictWriter(f,fieldnames=["start_unix","end_unix","reference","coverage","v3","atria_v4_adapter"])
        writer.writeheader()
        writer.writerows(rows)
    print(json.dumps(metrics,indent=2,allow_nan=False))


if __name__ == "__main__":
    main()
