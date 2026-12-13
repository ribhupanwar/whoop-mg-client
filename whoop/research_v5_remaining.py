"""V5 research adapters: matched multimodal evidence, leakage-safe sleep
evaluation, HARNet input preparation, and a common release-evidence report.

No trained weights, automatic promotion, BLE writes or physiological scores.
All acceptance thresholds are explicit research policies, not WHOOP constants.
"""
from __future__ import annotations

from dataclasses import dataclass
from math import cos, isfinite, pi, sin
from statistics import mean, median
from typing import Iterable


@dataclass(frozen=True)
class RateEvidence:
    start: int
    end: int
    source: str
    rpm: float
    coverage: float
    quality_pass: bool
    clock_verified: bool


@dataclass(frozen=True)
class FusionEvidence:
    start: int
    end: int
    sources: tuple[str, ...]
    rpm: float | None
    reason: str | None


def fuse_rate_window(start: int, end: int, evidence: Iterable[RateEvidence]) -> FusionEvidence:
    """Compare identical intervals only, not neighboring or overlapping bursts.
    Optical and RR derived from the same PPG are not independent ground truth.
    IMU-only corroboration cannot manufacture a missing cardiac/optical rate.
    """
    if not 40 <= end-start <= 60:
        raise ValueError("expected a complete 40–60 second interval")
    qualified = {}
    conflicts = set()
    for r in evidence:
        if (r.start,r.end) != (start,end) or r.source not in ("rr","optical","imu"):
            continue
        if (not r.quality_pass or not r.clock_verified or not isfinite(r.rpm)
                or not 8 <= r.rpm <= 25 or not isfinite(r.coverage)
                or not 0.8 <= r.coverage <= 1):
            continue
        if r.source in qualified and qualified[r.source] != r:
            conflicts.add(r.source)
        qualified[r.source] = r
    sources = tuple(sorted(qualified))
    def result(rpm=None, reason=None):
        return FusionEvidence(start,end,sources,rpm,reason)
    if conflicts:
        return result(reason="conflicting repeated evidence")
    if "rr" not in qualified or not ({"optical","imu"} & qualified.keys()):
        return result(reason="needs RR and matched corroboration")
    rates = [r.rpm for r in qualified.values()]
    if max(rates)-min(rates) > 2:
        return result(reason="modalities disagree")
    return result(round(median(rates),1))


def nightly_fusion(windows: Iterable[FusionEvidence], expected: Iterable[tuple[int,int]]):
    """Report missing windows; no duplicate or overlapping votes."""
    intervals = sorted(expected)
    if (len(set(intervals)) != len(intervals)
            or any(not 40 <= b-a <= 60 for a,b in intervals)
            or any(b>c for (a,b),(c,d) in zip(intervals,intervals[1:]))):
        raise ValueError("invalid expected schedule")
    by_interval = {}
    for w in windows:
        key = (w.start,w.end)
        if key in by_interval and by_interval[key] != w:
            raise ValueError("conflicting fusion result")
        by_interval[key] = w
    valid = [by_interval[k].rpm for k in intervals if k in by_interval
             and by_interval[k].rpm is not None and isfinite(by_interval[k].rpm)
             and 8 <= by_interval[k].rpm <= 25]
    agreeing = [v for v in valid if abs(v-median(valid)) <= 2] if valid else []
    accepted = len(agreeing)>=3 and 3*len(agreeing)>=2*len(intervals)
    return {"expected":len(intervals),"usable":len(valid),"agreeing":len(agreeing),
            "rpm":round(median(agreeing),1) if accepted else None}


@dataclass(frozen=True)
class MotionPoint:
    seconds: float
    axes_g: tuple[float,float,float]
    wearing: bool


def harnet10_input(points: list[MotionPoint], start: float, *,
                   axis_map: tuple[int,int,int], calibration_verified: bool,
                   clock_verified: bool) -> tuple[tuple[float,...],...] | None:
    """HARNet 3x300 input candidate from contiguous 100 Hz calibrated V21.

    Explicit signed axis permutation: +1/-1 means source X/-X etc.
    Needs 0.2 seconds of real context on both edges for a 41-tap low-pass
    filter. No zero padding, interpolation across packet gaps, normalization
    learned from test data, or sensor calibration inferred from rail values.
    The source/model-specific orientation and weights still need validation.
    """
    if sorted(abs(i) for i in axis_map) != [1,2,3]:
        raise ValueError("axis_map must be a signed permutation")
    if not calibration_verified or not clock_verified or not isfinite(start) or len(points)!=1040:
        return None
    for i,p in enumerate(points):
        expected=start-0.2+i/100
        if (not p.wearing or not isfinite(p.seconds) or abs(p.seconds-expected)>0.001
                or len(p.axes_g)!=3 or any(not isfinite(v) or abs(v)>=15.99 for v in p.axes_g)):
            return None
    # 12 Hz low-pass before 30 Hz decimation; windowed-sinc with Hamming taper.
    cutoff=12/100
    kernel=[]
    for k in range(-20,21):
        ideal=2*cutoff if k==0 else sin(2*pi*cutoff*k)/(pi*k)
        kernel.append(ideal*(0.54+0.46*cos(pi*k/20)))
    total=sum(kernel)
    kernel=[v/total for v in kernel]
    def filtered(index, axis):
        return sum(kernel[k+20]*points[index+k].axes_g[axis] for k in range(-20,21))
    channels=[]
    for signed_axis in axis_map:
        axis=abs(signed_axis)-1
        sign=1 if signed_axis>0 else -1
        channel=[]
        for i in range(300):
            x=20+i*100/30
            lo=int(x)
            fraction=x-lo
            a=filtered(lo,axis)
            b=filtered(lo+1,axis)
            channel.append(sign*(a+(b-a)*fraction))
        channels.append(tuple(channel))
    return tuple(channels)


def sleep_subject_holdout(rows: Iterable[dict], held_out_subject: str, *, iterations=160):
    """Fit the existing STRAP sleep classifier, with entire subjects held out.
    Each subject is parsed independently to allow shared wall-clock timestamps.
    No reference stages from the held-out subject enter normalization or fitting.
    This is not a trained SLAMSS model.
    """
    from .sleep_ai_max import parse_rows, fit, evaluate
    by_subject={}
    for row in rows:
        subject=row.get("subject")
        if not subject:
            raise ValueError("missing subject identity")
        by_subject.setdefault(subject,[]).append(row)
    if held_out_subject not in by_subject or len(by_subject)<3:
        raise ValueError("requires held-out subject and at least two training subjects")
    train=[]
    for subject in sorted(by_subject):
        if subject!=held_out_subject:
            train.extend(parse_rows(by_subject[subject]))
    test=parse_rows(by_subject[held_out_subject])
    model=fit(train,iterations=iterations)
    return {"training_subjects":len(by_subject)-1,"held_out_subject":held_out_subject,
            "report":evaluate(test,model)}


@dataclass(frozen=True)
class MetricObservation:
    key: int
    reference: float | None
    baseline: float | None
    candidate: float | None


def heldout_release_evidence(rows: Iterable[MetricObservation], *, trained_through: int,
                             minimum_common: int, minimum_coverage: float,
                             min_mae_gain: float):
    """Generic fixed-cutoff paired evidence for Recovery/Strain/VO2/Healthspan.
    The caller must supply genuinely independent reference and frozen outputs;
    timestamps alone cannot prove how model weights were trained.
    This report never authorizes production promotion.
    """
    if minimum_common<1 or not 0<minimum_coverage<=1 or not isfinite(min_mae_gain) or min_mae_gain<0:
        raise ValueError("invalid evaluation policy")
    all_rows=list(rows)
    if len({r.key for r in all_rows})!=len(all_rows):
        raise ValueError("duplicate observation keys")
    def valid(v):
        return v is not None and isfinite(v)
    ref=[r for r in all_rows if r.key>trained_through and valid(r.reference)]
    common=[r for r in ref if valid(r.baseline) and valid(r.candidate)]
    old_coverage=sum(valid(r.baseline) for r in ref)/len(ref) if ref else 0
    new_coverage=sum(valid(r.candidate) for r in ref)/len(ref) if ref else 0
    old_mae=mean(abs(r.baseline-r.reference) for r in common) if common else None
    new_mae=mean(abs(r.candidate-r.reference) for r in common) if common else None
    common_coverage=len(common)/len(ref) if ref else 0
    reasons=[]
    if len(common)<minimum_common:
        reasons.append("too few common holdout observations")
    if common_coverage<minimum_coverage or new_coverage<old_coverage:
        reasons.append("insufficient or regressed coverage")
    if old_mae is None or new_mae is None or old_mae-new_mae<=min_mae_gain:
        reasons.append("required paired improvement not established")
    return {"reference_count":len(ref),"common_count":len(common),"common_coverage":common_coverage,
            "baseline_coverage":old_coverage,"candidate_coverage":new_coverage,
            "baseline_mae":old_mae,"candidate_mae":new_mae,
            "candidate_bias":mean(r.candidate-r.reference for r in common) if common else None,
            "numeric_gate_pass":not reasons,"reasons":reasons,
            "production_promotion_authorized":False}
