"""Four-stage sleep stager over a sleep window the detector already found.

This is an APPROXIMATION, not PSG-validated staging. It exists because the
band's v18 stream carries the channels a transparent rule stager needs — 1 Hz
HR, beat-to-beat R-R, and a gravity vector — and because silence is not more
honest than a labelled estimate. Every stage figure the app shows is marked as
an estimate.

The recipe is the published sleeplab-style approach NOOP's SleepStagerV2
documents (a 30 s-epoch HMM over cardiorespiratory features), reimplemented
here from its description rather than copied:

  1. per-night z-scores of HR, 5-minute HR variability, movement fraction and
     R-R RSA regularity;
  2. a deep gate on the night's own 12-minute HR-flatness percentile;
  3. a soft sleep-cycle prior (deep early, REM rising, plus REM/deep latency
     guards measured from the first sustained sleep run);
  4. a wake gate on peak jerk relative to the night's own quiescent floor;
  5. Viterbi smoothing with a sticky transition matrix.

Two departures from that recipe, both deliberate:

  * Full-night scoring requires 50 % measured-second HR coverage. Partial
    nights retain at least an hour of valid epochs and leave gaps unclassified.
  * Deep/REM latency guards use absolute minutes from the run's onset, so a
    long window cannot stretch the first-REM guard.

Reported four-class agreement for this family of rules on wrist data is low
(kappa ~0.1-0.4 against PSG); treat the hypnogram as a plausible shape, never
as a clinical reading.
"""

from __future__ import annotations

import statistics
from bisect import bisect_left, bisect_right
from dataclasses import dataclass, field
import math
from statistics import median

from .health import SleepPeriod
from .records import V18Sample

EPOCH_S = 30
MIN_HR_COVERAGE = 0.5
MIN_BEATS_PER_EPOCH = 12
STAGE_NAMES = ("deep", "rem", "light", "awake")

# Fixed a priori from sleep physiology and population base rates; not fit to
# any labels. Adult TST is roughly 50 % light, 22 % REM, 15 % deep, 10 % wake.
BASE_LOG_PRIOR = {
    "light": math.log(0.50),
    "deep": math.log(0.15),
    "rem": math.log(0.22),
    "awake": math.log(0.10),
}

# Deep is eligible only in the night's lowest ~25 % HR-flatness epochs.
DEEP_GATE_THRESHOLD = 0.25
DEEP_GATE_SLOPE = 5.0

# Motion thresholds are relative to the night's own quiescent jerk floor, so
# the rule self-calibrates to the band's gravity scale and the wearer's fit.
JERK_FLOOR_MOVE_MULT = 38.0
JERK_FLOOR_GATE_MULT = 55.0
MOTION_GATE_BOOST = 2.0
RESP_WEIGHT = 0.6

TRANSITION = {
    "deep": {"deep": 0.86, "rem": 0.007, "light": 0.126, "awake": 0.007},
    "rem": {"deep": 0.005, "rem": 0.88, "light": 0.10, "awake": 0.015},
    "light": {"deep": 0.06, "rem": 0.06, "light": 0.85, "awake": 0.03},
    "awake": {"deep": 0.0, "rem": 0.0, "light": 0.10, "awake": 0.90},
}

REM_LATENCY_PENALTY = 3.0
REM_LATENCY_MINUTES = 60.0
DEEP_LATENCY_PENALTY = 3.0
DEEP_LATENCY_MINUTES = 20.0
ONSET_SUSTAINED_EPOCHS = 10

RR_MIN_MS = 300.0
RR_MAX_MS = 2000.0
RR_RESAMPLE_HZ = 4.0
RSA_BAND_HZ = (0.15, 0.40)


@dataclass
class StageSegment:
    """Half-open [start_unix, end_unix) span carrying one stage label."""

    start_unix: int
    end_unix: int
    stage: str  # "wake" | "light" | "deep" | "rem"

    @property
    def duration_s(self) -> int:
        return self.end_unix - self.start_unix

    @property
    def minutes(self) -> float:
        return self.duration_s / 60.0


@dataclass
class SleepStaging:
    segments: list[StageSegment] = field(default_factory=list)
    deep_min: float = 0.0
    light_min: float = 0.0
    rem_min: float = 0.0
    wake_min: float = 0.0
    epochs: int = 0
    hr_coverage: float = 0.0
    reason: str | None = None

    @property
    def asleep_min(self) -> float:
        return self.deep_min + self.light_min + self.rem_min

    @property
    def restorative_min(self) -> float:
        return self.deep_min + self.rem_min

    @property
    def total_min(self) -> float:
        return self.asleep_min + self.wake_min

    def stage_minutes(self, stage: str) -> float:
        return {
            "deep": self.deep_min,
            "light": self.light_min,
            "rem": self.rem_min,
            "wake": self.wake_min,
        }.get(stage, 0.0)


@dataclass
class _Epoch:
    start: int
    hr: float | None
    hr_var: float | None
    hr_flat11: float | None
    move_frac: float | None
    jerk_max: float
    resp_reg: float | None
    clock: float
    jerk_scale: float
    minutes: float
    end: int | None = None


def _zfun(values: list[float | None]):
    present = [v for v in values if v is not None]
    if not present:
        return lambda _value: 0.0
    mean = sum(present) / len(present)
    variance = sum((v - mean) ** 2 for v in present) / len(present)
    sd = math.sqrt(variance) if variance > 0 else 1.0
    return lambda value: 0.0 if value is None else (value - mean) / sd


def _percentile_rank(sorted_values: list[float], value: float | None) -> float:
    if value is None or not sorted_values:
        return 0.5
    return bisect_right(sorted_values, value) / len(sorted_values)


def _resp_regularity(beats: list[tuple[int, float]]) -> float | None:
    """Peakedness of RSA power in 0.15-0.40 Hz over a 4 Hz resampled beat train."""
    if len(beats) < MIN_BEATS_PER_EPOCH:
        return None
    beats = sorted(beats, key=lambda b: (b[0], b[1]))
    t0 = beats[0][0]
    t1 = beats[-1][0]
    if t1 <= t0:
        return None
    step = 1.0 / RR_RESAMPLE_HZ
    count = math.ceil((t1 - t0) / step - 1e-9)
    if count < 16:
        return None

    grid: list[float] = []
    seg = 0
    for index in range(count):
        t = t0 + step * index
        while seg < len(beats) - 2 and beats[seg + 1][0] < t:
            seg += 1
        ta, va = beats[seg]
        tb, vb = beats[seg + 1]
        if tb <= ta:
            grid.append(va)
        else:
            fraction = min(max((t - ta) / (tb - ta), 0.0), 1.0)
            grid.append(va + fraction * (vb - va))

    mean = sum(grid) / len(grid)
    grid = [value - mean for value in grid]

    lo = math.ceil(RSA_BAND_HZ[0] * step * count)
    hi = math.floor(RSA_BAND_HZ[1] * step * count)
    if hi < lo or lo < 0:
        return None
    max_power = 0.0
    sum_power = 0.0
    for k in range(lo, hi + 1):
        # Goertzel computes the identical DFT bin power with 1 cosine per bin
        # instead of 2N sin/cos evaluations across ~1,000 overnight epochs.
        coeff = 2.0 * math.cos(2.0 * math.pi * k / count)
        prev = 0.0
        bprev = 0.0
        for value in grid:
            cur = value + coeff * prev - bprev
            bprev = prev
            prev = cur
        power = bprev * bprev + prev * prev - coeff * prev * bprev
        sum_power += power
        if power > max_power:
            max_power = power
    if sum_power == 0.0:
        return None
    return max_power / sum_power


def _features(
    start: int,
    end: int,
    sec_hr: dict[int, float],
    sec_gravity: dict[int, tuple[float, float, float]],
    rr_by_sec: dict[int, list[float]],
) -> list[_Epoch]:
    span = max(1, end - start)
    first = (start // EPOCH_S) * EPOCH_S

    raw: list[tuple[int, float | None, float | None, float | None, list[float], int, float, float | None, float, float]] = []
    all_jerks: list[float] = []

    lo_idx = start - 360
    hi_idx = end + 420
    n_tot = hi_idx - lo_idx + 1
    p_cnt = [0] * (n_tot + 1)
    p_sum = [0.0] * (n_tot + 1)
    p_sq = [0.0] * (n_tot + 1)
    for k in range(n_tot):
        sec = lo_idx + k
        val = sec_hr.get(sec)
        if val is not None:
            p_cnt[k + 1] = p_cnt[k] + 1
            p_sum[k + 1] = p_sum[k] + val
            p_sq[k + 1] = p_sq[k] + val * val
        else:
            p_cnt[k + 1] = p_cnt[k]
            p_sum[k + 1] = p_sum[k]
            p_sq[k + 1] = p_sq[k]

    def window_std(lo: int, hi: int) -> float | None:
        a = max(0, lo - lo_idx)
        b = min(n_tot, hi - lo_idx)
        c = p_cnt[b] - p_cnt[a]
        if c < 2:
            return None
        s = p_sum[b] - p_sum[a]
        sq = p_sq[b] - p_sq[a]
        return math.sqrt(max(0.0, sq / c - (s / c) ** 2))

    grid_start = first
    while grid_start < end:
        epoch_start = max(start, grid_start)
        epoch_end = min(end, grid_start + EPOCH_S)
        hrs: list[float] = []
        for second in range(epoch_start, epoch_end):
            value = sec_hr.get(second)
            if value is not None:
                hrs.append(value)
        valid = len(hrs) / (epoch_end - epoch_start) >= MIN_HR_COVERAGE

        jerks: list[float] = []
        if valid:
            for second in range(epoch_start + 1, epoch_end):
                a, b = sec_gravity.get(second - 1), sec_gravity.get(second)
                if a is None or b is None:
                    continue
                jerk = math.sqrt(sum((x - y) ** 2 for x, y in zip(a, b)))
                if math.isfinite(jerk):
                    jerks.append(jerk)
        all_jerks.extend(jerks)
        jerk_max = max(jerks) if jerks else 0.0

        five_lo = epoch_start - 150
        five_hi = epoch_end + 150
        eleven_lo = epoch_start - 330
        eleven_hi = epoch_end + 360

        beats: list[tuple[int, float]] = []
        if valid:
            for second in range(max(start, epoch_start - 90), min(end, epoch_end + 90)):
                for value in rr_by_sec.get(second, []):
                    beats.append((second, min(max(value, RR_MIN_MS), RR_MAX_MS)))

        raw.append(
            (
                epoch_start,
                sum(hrs) / len(hrs) if valid else None,
                window_std(max(start, five_lo), min(end, five_hi)) if valid else None,
                window_std(max(start, eleven_lo), min(end, eleven_hi)) if valid else None,
                jerks,
                epoch_end - epoch_start - 1,
                jerk_max,
                _resp_regularity(beats),
                ((epoch_start + epoch_end) / 2 - start) / span,
                ((epoch_start + epoch_end) / 2 - start) / 60.0,
            )
        )
        grid_start += EPOCH_S

    if not all_jerks:
        jerk_scale = 1e-6
    else:
        jerk_scale = median(all_jerks)
        if jerk_scale <= 0:
            jerk_scale = 1e-6
    move_threshold = jerk_scale * JERK_FLOOR_MOVE_MULT

    feats: list[_Epoch] = []
    for start_e, hr, hr_var, flat, jerks, gaps, jerk_max, resp, clock, minutes in raw:
        moves = sum(1 for jerk in jerks if jerk > move_threshold)
        feats.append(
            _Epoch(
                start=start_e,
                hr=hr,
                hr_var=hr_var,
                hr_flat11=flat,
                move_frac=(moves / len(jerks)
                           if gaps > 0 and len(jerks) / gaps >= 0.8 else None),
                jerk_max=jerk_max,
                resp_reg=resp,
                clock=clock,
                jerk_scale=jerk_scale,
                minutes=minutes,
                end=min(end, (start_e // EPOCH_S + 1) * EPOCH_S),
            )
        )
    return feats


def _motion_quiescent(epoch: _Epoch) -> bool:
    return (epoch.move_frac is not None and epoch.move_frac <= 0.0
            and epoch.jerk_max <= epoch.jerk_scale * JERK_FLOOR_GATE_MULT)


def _rem_latency_guard(minutes_since_onset: float) -> float:
    return REM_LATENCY_PENALTY * min(1.0, max(0.0, 1.0 - minutes_since_onset / REM_LATENCY_MINUTES))


def _deep_latency_guard(minutes_since_onset: float) -> float:
    return DEEP_LATENCY_PENALTY * min(1.0, max(0.0, 1.0 - minutes_since_onset / DEEP_LATENCY_MINUTES))


def _cycle_prior(clock: float, minutes_since_onset: float) -> dict[str, float]:
    return {
        "deep": 1.2 * max(0.0, 1.0 - clock / 0.55),
        "rem": 0.60 * clock - _rem_latency_guard(minutes_since_onset),
        "light": 0.0,
        "awake": 0.0,
    }


def _viterbi(emissions: list[dict[str, float]]) -> list[str]:
    if not emissions:
        return []
    log_transition = {
        source: {target: math.log(max(value, 1e-9)) for target, value in row.items()}
        for source, row in TRANSITION.items()
    }
    scores = dict(emissions[0])
    back: list[dict[str, str]] = []
    for index in range(1, len(emissions)):
        new_scores: dict[str, float] = {}
        pointers: dict[str, str] = {}
        for stage in STAGE_NAMES:
            best_prev = STAGE_NAMES[0]
            best = scores[best_prev] + log_transition[best_prev][stage]
            for previous in STAGE_NAMES[1:]:
                value = scores[previous] + log_transition[previous][stage]
                if value > best:
                    best = value
                    best_prev = previous
            new_scores[stage] = best + emissions[index][stage]
            pointers[stage] = best_prev
        scores = new_scores
        back.append(pointers)

    last = STAGE_NAMES[0]
    for stage in STAGE_NAMES[1:]:
        if scores[stage] > scores[last]:
            last = stage
    path = [last]
    for pointers in reversed(back):
        last = pointers[last]
        path.append(last)
    path.reverse()
    return path


def _sustained_sleep_onset(labels: list[str]) -> int | None:
    run = 0
    for index, label in enumerate(labels):
        if label == "awake":
            run = 0
            continue
        run += 1
        if run >= ONSET_SUSTAINED_EPOCHS:
            return index - ONSET_SUSTAINED_EPOCHS + 1
    return None


def _local_hr_zscores(feats: list[_Epoch], radius_epochs: int = 90) -> list[float]:
    """Local 90-minute rolling median/SD z-score for HR to remove circadian decay bias."""
    n = len(feats)
    radius_s = radius_epochs * EPOCH_S
    out: list[float] = []
    lo = 0
    hi = 0
    for i in range(n):
        hr = feats[i].hr
        if hr is None:
            out.append(0.0)
            continue
        t_min = feats[i].start - radius_s
        t_max = feats[i].start + radius_s
        while lo < n and feats[lo].start < t_min:
            lo += 1
        while hi < n and feats[hi].start < t_max:
            hi += 1
        window = [feats[j].hr for j in range(lo, hi) if feats[j].hr is not None]
        if not window:
            out.append(0.0)
            continue
        med = statistics.median(window)
        var = sum((x - med) ** 2 for x in window) / len(window)
        sd = max(1.0, math.sqrt(var))
        out.append((hr - med) / sd)
    return out


def _base_emissions(feats: list[_Epoch], population: list[_Epoch] | None = None) -> list[dict[str, float]]:
    if not feats:
        return []
    population = feats if population is None else population
    local_hr = _local_hr_zscores(feats)
    z_var = _zfun([f.hr_var for f in population])
    z_move = _zfun([f.move_frac for f in population])
    z_resp = _zfun([f.resp_reg for f in population])
    flat_sorted = sorted(v for v in (f.hr_flat11 for f in population) if v is not None)

    emissions: list[dict[str, float]] = []
    for index, f in enumerate(feats):
        lhr = local_hr[index]
        gate = DEEP_GATE_SLOPE * max(0.0, _percentile_rank(flat_sorted, f.hr_flat11) - DEEP_GATE_THRESHOLD)
        awake_cardiac = 0.8 * z_var(f.hr_var) + 0.4 * lhr
        if _motion_quiescent(f):
            awake_cardiac = min(0.0, awake_cardiac)
        emission = {
            "deep": -1.1 * z_var(f.hr_var) - 0.5 * z_move(f.move_frac) - gate + BASE_LOG_PRIOR["deep"],
            "rem": 0.6 * z_var(f.hr_var) - 0.6 * z_move(f.move_frac) + 0.4 * lhr + BASE_LOG_PRIOR["rem"],
            "light": BASE_LOG_PRIOR["light"],
            "awake": 1.0 * z_move(f.move_frac) + awake_cardiac + BASE_LOG_PRIOR["awake"],
        }
        # Pass 1 keeps the REM guard disabled; pass 2 re-adds it from the
        # onset this first pass finds.
        prior = _cycle_prior(f.clock, math.inf)
        for stage in STAGE_NAMES:
            emission[stage] += prior[stage]
        if f.jerk_max > f.jerk_scale * JERK_FLOOR_GATE_MULT:
            emission["awake"] += MOTION_GATE_BOOST
        if f.resp_reg is not None:
            value = z_resp(f.resp_reg)
            emission["deep"] += RESP_WEIGHT * value
            emission["rem"] -= RESP_WEIGHT * value
        emissions.append(emission)

    return emissions


def _labels_with_onset(feats: list[_Epoch], emissions: list[dict[str, float]],
                       origin: float | None) -> list[str]:
    emissions = [row.copy() for row in emissions]
    for index, f in enumerate(feats):
        since_onset = f.minutes - origin if origin is not None else math.inf
        emissions[index]["rem"] -= _rem_latency_guard(since_onset)
        emissions[index]["deep"] -= _deep_latency_guard(since_onset)
    labels = _viterbi(emissions)
    if origin is not None:
        for idx, feat in enumerate(feats):
            if feat.minutes < origin:
                labels[idx] = "awake"
    return labels


def _stage_epochs(feats: list[_Epoch]) -> list[str]:
    """Stage one contiguous measured run, retained for research callers."""
    if not feats:
        return []
    emissions = _base_emissions(feats)
    onset = _sustained_sleep_onset(_viterbi(emissions))
    origin = feats[onset].minutes if onset is not None else feats[0].minutes
    return _labels_with_onset(feats, emissions, origin)


def _labels_for_valid_runs(feats: list[_Epoch]) -> list[str | None]:
    """Restart the HMM at gaps; share only an evidenced session latency origin.

    This follows Swift's valid-run control flow. It is not a claim of complete
    Swift parity: auxiliary motion, RSA and firmware-state features still differ.
    """
    population = [f for f in feats if f.hr is not None]
    runs: list[list[int]] = []
    for index, feat in enumerate(feats):
        if feat.hr is None:
            continue
        if (not runs or index != runs[-1][-1] + 1
                or feats[runs[-1][-1]].end != feat.start):
            runs.append([])
        runs[-1].append(index)
    labels: list[str | None] = [None] * len(feats)
    run_feats = [[feats[i] for i in run] for run in runs]
    emissions = [_base_emissions(run, population) for run in run_feats]
    provisional = [_viterbi(rows) for rows in emissions]
    origin = None
    if runs:
        onset = _sustained_sleep_onset(provisional[0])
        if len(runs) == 1:
            origin = run_feats[0][onset if onset is not None else 0].minutes
        elif onset is not None and onset > 0 and "awake" in provisional[0][:onset]:
            origin = run_feats[0][onset].minutes
    for indices, run, rows in zip(runs, run_feats, emissions):
        for index, label in zip(indices, _labels_with_onset(run, rows, origin)):
            labels[index] = label
    return labels


def stage_sleep(samples: list[V18Sample], period: SleepPeriod) -> SleepStaging:
    """Stage one detected sleep window. Never invents stages without HR."""
    start = period.start_unix
    end = period.end_unix + 1  # SleepPeriod's end is inclusive
    if end <= start:
        return SleepStaging(reason="empty sleep window")

    # Keep this reference API's historical short-window refusal. Swift can
    # accept a covered clipped epoch; record that difference in the parity matrix.
    if end - start < EPOCH_S:
        return SleepStaging(reason=f"sleep window shorter than one {EPOCH_S} s epoch")

    ordered = sorted(samples, key=lambda s: s.unix)

    hr_sum: dict[int, float] = {}
    hr_count: dict[int, int] = {}
    gravity_sum: dict[int, list[float]] = {}
    rr_by_sec: dict[int, list[float]] = {}
    for sample in ordered:
        second = sample.unix
        if second < start or second >= end:
            continue
        if sample.heart_rate > 0:
            hr_sum[second] = hr_sum.get(second, 0.0) + sample.heart_rate
            hr_count[second] = hr_count.get(second, 0) + 1
        if sample.gravity_g is not None:
            current = gravity_sum.get(second)
            if current is None:
                gravity_sum[second] = [sample.gravity_g[0], sample.gravity_g[1], sample.gravity_g[2], 1.0]
            else:
                current[0] += sample.gravity_g[0]
                current[1] += sample.gravity_g[1]
                current[2] += sample.gravity_g[2]
                current[3] += 1.0
        for rr in sample.rr_intervals_ms:
            if RR_MIN_MS <= rr <= RR_MAX_MS:
                rr_by_sec.setdefault(second, []).append(float(rr))

    sec_hr = {second: total / hr_count[second] for second, total in hr_sum.items()}
    sec_gravity = {
        second: (values[0] / values[3], values[1] / values[3], values[2] / values[3])
        for second, values in gravity_sum.items()
    }

    feats = _features(start, end, sec_hr, sec_gravity, rr_by_sec)
    hr_epochs = sum(1 for f in feats if f.hr is not None)
    coverage = len(sec_hr) / (end - start)
    coverage_reason = (
        f"heart rate covers {coverage * 100:.0f}% of the sleep window; "
        f"full-night scoring needs at least {MIN_HR_COVERAGE * 100:.0f}%"
    ) if coverage < MIN_HR_COVERAGE else None
    if coverage_reason is not None and hr_epochs < 120:
        return SleepStaging(
            epochs=hr_epochs,
            hr_coverage=coverage,
            reason=coverage_reason,
        )

    labels = _labels_for_valid_runs(feats)
    if len(labels) != len(feats):
        return SleepStaging(epochs=len(feats), hr_coverage=coverage, reason="staging produced no labels")

    segments: list[StageSegment] = []
    for index, (epoch, label) in enumerate(zip(feats, labels)):
        if label is None:
            continue
        stage = "wake" if label == "awake" else label
        seg_start = epoch.start
        seg_end = epoch.end
        assert seg_end is not None
        if segments and segments[-1].stage == stage and segments[-1].end_unix == seg_start:
            segments[-1].end_unix = seg_end
        else:
            segments.append(StageSegment(seg_start, seg_end, stage))

    result = SleepStaging(segments=segments, epochs=hr_epochs, hr_coverage=coverage,
                          reason=coverage_reason)
    for segment in segments:
        minutes = segment.minutes
        if segment.stage == "deep":
            result.deep_min += minutes
        elif segment.stage == "light":
            result.light_min += minutes
        elif segment.stage == "rem":
            result.rem_min += minutes
        elif segment.stage == "wake":
            result.wake_min += minutes
    return result


@dataclass(frozen=True)
class SleepStageShadowOptions:
    """Opt-in shadow-mode sleep staging options mirroring Swift `SleepStager.V2Options`.

    All defaults reproduce production V1 behavior. Non-default presets
    (`candidate_v4_quality_gated`, `candidate_v5`) run strictly in shadow mode
    until promoted through multi-night validation.
    """

    missing_flatness_neutral: bool = False
    midrank_flatness_rank: bool = False
    strict_rr_continuity: bool = False
    autonomic_ratio_weight: float = 0.0
    quiet_wake_corroborated_v4: bool = False
    state3_wake_override: bool = True
    min_rmssd_pairs: int = 20
    max_rr_artifact_fraction: float = 0.2
    min_nn_coverage: float = 0.0
    rmssd_requires_quiescence: bool = False
    light_to_deep_scale: float = 1.0
    deep_to_light_scale: float = 1.0
    light_to_rem_scale: float = 1.0
    rem_clock_prior_scale: float = 1.0

    @classmethod
    def candidate_v4_quality_gated(cls) -> "SleepStageShadowOptions":
        return cls(
            missing_flatness_neutral=True,
            midrank_flatness_rank=True,
            strict_rr_continuity=True,
            autonomic_ratio_weight=0.45,
            quiet_wake_corroborated_v4=True,
            state3_wake_override=True,
            min_nn_coverage=0.5,
            rmssd_requires_quiescence=True,
        )

    @classmethod
    def candidate_v5(cls) -> "SleepStageShadowOptions":
        """V5 shadow candidate: V4 quality-gated + REM/Deep consolidation."""
        return cls(
            missing_flatness_neutral=True,
            midrank_flatness_rank=True,
            strict_rr_continuity=True,
            autonomic_ratio_weight=0.45,
            quiet_wake_corroborated_v4=True,
            state3_wake_override=True,
            min_nn_coverage=0.5,
            rmssd_requires_quiescence=True,
            light_to_rem_scale=0.5,
            rem_clock_prior_scale=0.5,
            deep_to_light_scale=0.75,
        )


def _valid_rr_swift(sample: V18Sample) -> list[float]:
    return [float(rr) for rr in sample.rr_intervals_ms if RR_MIN_MS <= rr <= RR_MAX_MS]


def _finite_gravity_swift(sample: V18Sample) -> tuple[float, float, float] | None:
    if sample.gravity_g is None:
        return None
    x, y, z = sample.gravity_g
    if math.isfinite(x) and math.isfinite(y) and math.isfinite(z):
        return (float(x), float(y), float(z))
    return None


def _prefer_record_swift(sample: V18Sample, previous: V18Sample) -> bool:
    """Exact mirror of Swift `SleepStager.preferRecord(_:over:)`."""
    rr = _valid_rr_swift(sample)
    old_rr = _valid_rr_swift(previous)
    if len(rr) != len(old_rr):
        return len(rr) > len(old_rr)
    grav = _finite_gravity_swift(sample)
    old_grav = _finite_gravity_swift(previous)
    if (grav is not None) != (old_grav is not None):
        return grav is not None
    if sample.header.subsec_q15 != previous.header.subsec_q15:
        return sample.header.subsec_q15 < previous.header.subsec_q15
    if sample.header.record_index != previous.header.record_index:
        return sample.header.record_index < previous.header.record_index
    if sample.heart_rate != previous.heart_rate:
        return sample.heart_rate < previous.heart_rate
    if rr != old_rr:
        return rr < old_rr
    if grav is not None and old_grav is not None:
        return grav < old_grav
    return False


def _observed_motion_fraction_swift(moving: int, observed: int, expected: int) -> float | None:
    """Exact mirror of Swift `SleepStager.observedMotionFraction`."""
    if expected <= 0 or observed <= 0 or observed > expected or moving < 0 or moving > observed:
        return None
    if observed / expected < 0.8:
        return None
    return moving / observed


def _motion_quiescent_swift(
    move_frac: float | None,
    jerk_max: float,
    jerk_scale: float,
    dynamic_motion_fraction: float | None,
) -> bool:
    """Exact mirror of Swift `SleepStager.motionQuiescent`."""
    if move_frac is None and dynamic_motion_fraction is None:
        return False
    if move_frac is not None and move_frac > 0:
        return False
    if dynamic_motion_fraction is not None and dynamic_motion_fraction > 0:
        return False
    return jerk_max <= jerk_scale * JERK_FLOOR_GATE_MULT


def _beat_seconds_contiguous_swift(before: float, after: float, observed: set[int] | None) -> bool:
    """Exact mirror of Swift `SleepStager.beatSecondsContiguous`."""
    if not (math.isfinite(before) and math.isfinite(after) and after > before):
        return False
    lo = math.floor(before)
    hi = math.floor(after)
    if hi - lo > 1:
        return False
    if observed is not None:
        if lo not in observed or hi not in observed:
            return False
    return True


def _clean_rr_mask_swift(beats: list[tuple[float, float]]) -> list[bool]:
    """Exact mirror of Swift `SleepStager.cleanRRMask`."""
    n = len(beats)
    clean = [False] * n
    for i in range(n):
        t, rr = beats[i]
        if not (math.isfinite(t) and math.isfinite(rr) and RR_MIN_MS <= rr <= RR_MAX_MS):
            continue
        neighbors = [
            beats[j][1]
            for j in range(max(0, i - 2), min(n, i + 3))
            if math.isfinite(beats[j][1]) and RR_MIN_MS <= beats[j][1] <= RR_MAX_MS
        ]
        if not neighbors:
            continue
        med = statistics.median(neighbors)
        clean[i] = abs(rr - med) <= 0.20 * med
    return clean


def _rr_quality_swift(
    beats: list[tuple[float, float]],
    min_pairs: int = 20,
    expected_beats: float | None = None,
    observed_seconds: set[int] | None = None,
) -> tuple[float | None, float | None, int, float | None, float | None]:
    """Exact mirror of Swift `SleepStager.rrQuality`.

    Returns (rmssd, sdnn, pairs, artifact_fraction, nn_coverage).
    """
    count = len(beats)

    def raw_cov(clean_n: int) -> float | None:
        if expected_beats is None or not math.isfinite(expected_beats) or expected_beats <= 0:
            return None
        ratio = clean_n / expected_beats
        return ratio if math.isfinite(ratio) else None

    def cov(clean_n: int) -> float | None:
        r = raw_cov(clean_n)
        return min(1.0, r) if r is not None else None

    if count == 0:
        return (None, None, 0, None, cov(0))
    if count < 3 or count > 2048:
        return (None, None, 0, None if count < 3 else 1.0, cov(0) if count < 3 else None)

    clean = _clean_rr_mask_swift(beats)
    sum_sq = 0.0
    pairs = 0
    for i in range(1, count):
        if not (clean[i] and clean[i - 1]):
            continue
        if not (beats[i][0] > beats[i - 1][0] and _beat_seconds_contiguous_swift(beats[i - 1][0], beats[i][0], observed_seconds)):
            continue
        diff = beats[i][1] - beats[i - 1][1]
        sum_sq += diff * diff
        pairs += 1

    clean_rr = [beats[i][1] for i in range(count) if clean[i]]
    clean_count = len(clean_rr)
    artifact = 1.0 - clean_count / count
    rmssd = math.sqrt(sum_sq / pairs) if pairs >= max(1, min_pairs) else None
    if clean_count >= max(2, min_pairs):
        mean_rr = sum(clean_rr) / clean_count
        sdnn = math.sqrt(sum((x - mean_rr) ** 2 for x in clean_rr) / (clean_count - 1))
    else:
        sdnn = None
    return (rmssd, sdnn, pairs, artifact, cov(clean_count))


def _contiguous_resp_regularity_swift(beats: list[tuple[float, float]]) -> float | None:
    """Exact mirror of Swift `SleepStager.contiguousRespRegularity`."""
    if len(beats) < MIN_BEATS_PER_EPOCH:
        return None
    t0 = beats[0][0]
    t1 = beats[-1][0]
    if t1 <= t0:
        return None
    step = 1.0 / RR_RESAMPLE_HZ
    count = math.ceil((t1 - t0) / step - 1e-9)
    if count < 16:
        return None

    grid: list[float] = []
    seg = 0
    for index in range(count):
        t = t0 + step * index
        while seg < len(beats) - 2 and beats[seg + 1][0] < t:
            seg += 1
        ta, va = beats[seg]
        tb, vb = beats[seg + 1]
        if tb <= ta:
            grid.append(va)
        else:
            fraction = min(max((t - ta) / (tb - ta), 0.0), 1.0)
            grid.append(va + fraction * (vb - va))

    mean = sum(grid) / len(grid)
    grid = [value - mean for value in grid]

    lo = math.ceil(RSA_BAND_HZ[0] * step * count)
    hi = math.floor(RSA_BAND_HZ[1] * step * count)
    if hi < lo or lo < 0:
        return None
    max_power = 0.0
    sum_power = 0.0
    for k in range(lo, hi + 1):
        coeff = 2.0 * math.cos(2.0 * math.pi * k / count)
        prev = 0.0
        bprev = 0.0
        for value in grid:
            cur = value + coeff * prev - bprev
            bprev = prev
            prev = cur
        power = max(0.0, bprev * bprev + prev * prev - coeff * prev * bprev)
        sum_power += power
        if power > max_power:
            max_power = power
    if sum_power == 0.0:
        return None
    return max_power / sum_power


def _resp_regularity_swift(
    beats: list[tuple[float, float]],
    *,
    strict: bool,
) -> float | None:
    """Exact mirror of Swift `SleepStager.respRegularity` / `strictRespRegularity`."""
    if strict:
        if len(beats) < MIN_BEATS_PER_EPOCH or len(beats) > 2048:
            return None
        clean = _clean_rr_mask_swift(beats)
        runs: list[list[tuple[float, float]]] = []
        current: list[tuple[float, float]] = []
        for idx, beat in enumerate(beats):
            if not clean[idx]:
                if current:
                    runs.append(current)
                    current = []
                continue
            if current and not _beat_seconds_contiguous_swift(current[-1][0], beat[0], None):
                runs.append(current)
                current = []
            current.append(beat)
        if current:
            runs.append(current)
    else:
        runs = []
        for beat in beats:
            if not (math.isfinite(beat[0]) and math.isfinite(beat[1])):
                continue
            if runs and beat[0] > runs[-1][-1][0] and _beat_seconds_contiguous_swift(runs[-1][-1][0], beat[0], None):
                runs[-1].append(beat)
            else:
                runs.append([beat])

    ordered = sorted(enumerate(runs), key=lambda item: (-len(item[1]), item[0]))
    for _, run in ordered:
        val = _contiguous_resp_regularity_swift(run)
        if val is not None and math.isfinite(val):
            return val
    return None


def _hr_window_std_swift(
    times: list[int], sums: list[float], squares: list[float], lo: int, hi: int
) -> float | None:
    if hi <= lo:
        return None
    first = bisect_left(times, lo)
    last = bisect_left(times, hi)
    count = last - first
    if count < 2:
        return None
    mean = (sums[last] - sums[first]) / count
    mean_sq = (squares[last] - squares[first]) / count
    return math.sqrt(max(0.0, mean_sq - mean * mean))


def _transition_table(options: SleepStageShadowOptions) -> dict[str, dict[str, float]]:
    table = {src: dict(row) for src, row in TRANSITION.items()}
    # Preserve the legacy Light-to-Deep-only budget when REM is neutral.
    rem_scale = options.light_to_rem_scale
    if not math.isfinite(rem_scale) or rem_scale < 0:
        rem_scale = 1.0
    if rem_scale == 1.0:
        if (options.light_to_deep_scale != 1.0
                and math.isfinite(options.light_to_deep_scale)
                and options.light_to_deep_scale >= 0):
            row = table["light"]
            available = row["deep"] + row["light"]
            row["deep"] = min(available, max(0.0, row["deep"] * options.light_to_deep_scale))
            row["light"] = available - row["deep"]
    else:
        row = table["light"]
        base_d = row["deep"]
        base_r = row["rem"]
        budget = base_d + base_r + row["light"]
        nd = max(0.0, base_d * options.light_to_deep_scale) if math.isfinite(options.light_to_deep_scale) and options.light_to_deep_scale >= 0 else base_d
        nr = max(0.0, base_r * options.light_to_rem_scale) if math.isfinite(options.light_to_rem_scale) and options.light_to_rem_scale >= 0 else base_r
        outgoing = nd + nr
        if outgoing > budget and outgoing > 0:
            scale = budget / outgoing
            row["deep"] = nd * scale
            row["rem"] = nr * scale
            row["light"] = 0.0
        else:
            row["deep"] = nd
            row["rem"] = nr
            row["light"] = budget - outgoing
    if options.deep_to_light_scale != 1.0 and math.isfinite(options.deep_to_light_scale) and options.deep_to_light_scale >= 0:
        row = table["deep"]
        base_l = row["light"]
        available = base_l + row["deep"]
        nl = min(available, max(0.0, base_l * options.deep_to_light_scale))
        row["light"] = nl
        row["deep"] = available - nl
    return table


def _viterbi_with_table(emissions: list[dict[str, float]], table: dict[str, dict[str, float]]) -> list[str]:
    if not emissions:
        return []
    log_transition = {
        source: {target: math.log(max(value, 1e-9)) for target, value in row.items()}
        for source, row in table.items()
    }
    scores = dict(emissions[0])
    back: list[dict[str, str]] = []
    for index in range(1, len(emissions)):
        new_scores: dict[str, float] = {}
        pointers: dict[str, str] = {}
        for stage in STAGE_NAMES:
            best_prev = STAGE_NAMES[0]
            best = scores[best_prev] + log_transition[best_prev][stage]
            for previous in STAGE_NAMES[1:]:
                value = scores[previous] + log_transition[previous][stage]
                if value > best:
                    best = value
                    best_prev = previous
            new_scores[stage] = best + emissions[index][stage]
            pointers[stage] = best_prev
        scores = new_scores
        back.append(pointers)
    last = STAGE_NAMES[0]
    for stage in STAGE_NAMES[1:]:
        if scores[stage] > scores[last]:
            last = stage
    path = [last]
    for pointers in reversed(back):
        last = pointers[last]
        path.append(last)
    path.reverse()
    return path


def stage_sleep_shadow(
    samples: list[V18Sample],
    period: SleepPeriod,
    options: SleepStageShadowOptions | None = None,
) -> SleepStaging:
    """Shadow-mode four-stage sleep stager with 1-to-1 Swift `SleepStager.V2Options` parity.

    When `options` is None or all defaults, delegates directly to production `stage_sleep`.
    Otherwise matches Swift deduplication (`preferRecord`), `strictRRContinuity`,
    210 s RR/RSA windows, `observedMotionFraction`, `motionQuiescent`, `robustHRReference`,
    `qualifiedRMSSD`, and sustained active `sleepState == 3` override behavior.
    """
    if options is None or options == SleepStageShadowOptions():
        return stage_sleep(samples, period)

    start = period.start_unix
    end = period.end_unix + 1
    if end <= start:
        return SleepStaging(reason="empty sleep window")

    # Deduplicate worn seconds in [start, end) identically to Swift `preferRecord`.
    records: dict[int, V18Sample] = {}
    for sample in samples:
        second = sample.unix
        if second < start or second >= end:
            continue
        if not sample.wearing or not (35 <= sample.heart_rate <= 220):
            continue
        prev = records.get(second)
        if prev is not None and not _prefer_record_swift(sample, prev):
            continue
        records[second] = sample

    sec_hr: dict[int, float] = {}
    sec_gravity: dict[int, tuple[float, float, float]] = {}
    rr_by_sec: dict[int, list[float]] = {}
    sec_dyn: dict[int, float] = {}
    for second, sample in records.items():
        sec_hr[second] = float(sample.heart_rate)
        grav = _finite_gravity_swift(sample)
        if grav is not None:
            sec_gravity[second] = grav
        rr_by_sec[second] = (
            [float(x) for x in sample.rr_intervals_ms]
            if options.strict_rr_continuity
            else _valid_rr_swift(sample)
        )
        if sample.dynamic_accel_g is not None and math.isfinite(sample.dynamic_accel_g) and sample.dynamic_accel_g >= 0:
            sec_dyn[second] = float(sample.dynamic_accel_g)

    # Sparse prefix moments for HR window SD (clamped to [start, end), matching Swift).
    ordered_hr = sorted(sec_hr.items())
    hr_times = [t for t, _ in ordered_hr]
    hr_sums = [0.0]
    hr_squares = [0.0]
    for _, val in ordered_hr:
        hr_sums.append(hr_sums[-1] + val)
        hr_squares.append(hr_squares[-1] + val * val)

    observed_set = set(sec_hr.keys()) if options.strict_rr_continuity else None
    span = float(end - start)
    grid_start = start - ((start % EPOCH_S + EPOCH_S) % EPOCH_S)

    raws: list[dict] = []
    all_jerks: list[float] = []
    cur = grid_start
    while cur < end:
        ep_start = max(start, cur)
        ep_end = min(end, cur + EPOCH_S)
        ep_len = ep_end - ep_start
        hrs = [sec_hr[s] for s in range(ep_start, ep_end) if s in sec_hr]
        valid = (len(hrs) / ep_len) >= MIN_HR_COVERAGE

        dyn_vals = [sec_dyn[s] for s in range(ep_start, ep_end) if s in sec_dyn]
        dyn_frac = _observed_motion_fraction_swift(
            moving=sum(1 for v in dyn_vals if v >= 0.12),
            observed=len(dyn_vals),
            expected=ep_len,
        )

        jerks: list[float] = []
        if valid:
            for s in range(ep_start + 1, ep_end):
                a = sec_gravity.get(s - 1)
                b = sec_gravity.get(s)
                if a is None or b is None:
                    continue
                dx, dy, dz = a[0] - b[0], a[1] - b[1], a[2] - b[2]
                jk = math.sqrt(dx * dx + dy * dy + dz * dz)
                if math.isfinite(jk):
                    jerks.append(jk)
            all_jerks.extend(jerks)

        beats: list[tuple[float, float]] = []
        expected_beats = 0.0
        if valid:
            for s in range(max(start, ep_start - 90), min(end, ep_end + 90)):
                hr_s = sec_hr.get(s)
                if hr_s is not None:
                    expected_beats += hr_s / 60.0
                vals = rr_by_sec.get(s)
                if not vals:
                    continue
                n_vals = len(vals)
                for idx, rr in enumerate(vals):
                    beats.append((float(s) + idx / n_vals, rr))

        midpoint = (ep_start + ep_end) / 2.0 - start
        rr_q = (
            _rr_quality_swift(
                beats,
                min_pairs=max(1, options.min_rmssd_pairs),
                expected_beats=expected_beats,
                observed_seconds=observed_set,
            )
            if valid
            else (None, None, 0, None, None)
        )
        raws.append(
            dict(
                start=ep_start,
                end=ep_end,
                hr=(sum(hrs) / len(hrs)) if valid else None,
                hr_var=_hr_window_std_swift(hr_times, hr_sums, hr_squares, max(start, ep_start - 150), min(end, ep_end + 150)) if valid else None,
                hr_flat11=_hr_window_std_swift(hr_times, hr_sums, hr_squares, max(start, ep_start - 330), min(end, ep_end + 360)) if valid else None,
                jerks=jerks,
                jerk_max=max(jerks) if jerks else 0.0,
                dyn_frac=dyn_frac,
                resp_reg=_resp_regularity_swift(beats, strict=options.strict_rr_continuity) if valid else None,
                rmssd=rr_q[0],
                sdnn=rr_q[1],
                rr_pairs=rr_q[2],
                rr_artifact=rr_q[3],
                nn_cov=rr_q[4],
                clock=midpoint / span,
                minutes=midpoint / 60.0,
            )
        )
        cur += EPOCH_S

    if all_jerks:
        med_j = statistics.median(all_jerks)
        jerk_scale = med_j if med_j > 0 else 1e-6
    else:
        jerk_scale = 1e-6
    move_thresh = jerk_scale * JERK_FLOOR_MOVE_MULT

    feats: list[_Epoch] = []
    ep_meta: list[dict] = []
    for raw in raws:
        moves = sum(1 for j in raw["jerks"] if j > move_thresh)
        move_frac = _observed_motion_fraction_swift(
            moving=moves,
            observed=len(raw["jerks"]),
            expected=raw["end"] - raw["start"] - 1,
        )
        feats.append(
            _Epoch(
                start=raw["start"],
                end=raw["end"],
                hr=raw["hr"],
                hr_var=raw["hr_var"],
                hr_flat11=raw["hr_flat11"],
                move_frac=move_frac,
                jerk_max=raw["jerk_max"],
                resp_reg=raw["resp_reg"],
                clock=raw["clock"],
                jerk_scale=jerk_scale,
                minutes=raw["minutes"],
            )
        )
        ep_meta.append(
            dict(
                dyn_frac=raw["dyn_frac"],
                rmssd=raw["rmssd"],
                sdnn=raw["sdnn"],
                rr_pairs=raw["rr_pairs"],
                rr_artifact=raw["rr_artifact"],
                nn_cov=raw["nn_cov"],
            )
        )

    hr_epochs = sum(1 for f in feats if f.hr is not None)
    coverage = len(sec_hr) / (end - start)
    coverage_reason = (
        f"heart rate covers {round(coverage * 100):.0f}% of the sleep window; "
        f"full-night scoring needs at least {MIN_HR_COVERAGE * 100:.0f}%"
    ) if coverage < MIN_HR_COVERAGE else None
    if coverage_reason is not None and hr_epochs < 120:
        return SleepStaging(epochs=hr_epochs, hr_coverage=coverage, reason=coverage_reason)

    pop_idx = [i for i, f in enumerate(feats) if f.hr is not None]
    if not pop_idx:
        return SleepStaging(epochs=0, hr_coverage=coverage, reason="staging produced no labels")

    pop_hrs = [feats[i].hr for i in pop_idx if feats[i].hr is not None]
    if len(pop_hrs) >= 20:
        hr_med: float | None = statistics.median(pop_hrs)
        hr_mad = statistics.median([abs(x - hr_med) for x in pop_hrs])
        hr_scale: float | None = max(2.0, 1.4826 * hr_mad)
    else:
        hr_med, hr_scale = None, None

    z_var = _zfun([feats[i].hr_var for i in pop_idx])
    z_move = _zfun([feats[i].move_frac for i in pop_idx])
    z_resp = _zfun([feats[i].resp_reg for i in pop_idx])
    flat_sorted = sorted(feats[i].hr_flat11 for i in pop_idx if feats[i].hr_flat11 is not None)

    def pct_rank(val: float | None) -> float:
        if val is None or not flat_sorted:
            return 0.5
        if options.midrank_flatness_rank:
            lo = bisect_left(flat_sorted, val)
            hi = bisect_right(flat_sorted, val)
            return (lo + hi) / (2.0 * len(flat_sorted))
        return bisect_right(flat_sorted, val) / len(flat_sorted)

    def is_quiescent(i: int) -> bool:
        return _motion_quiescent_swift(
            feats[i].move_frac,
            feats[i].jerk_max,
            feats[i].jerk_scale,
            ep_meta[i]["dyn_frac"],
        )

    def qualified_rmssd(i: int) -> float | None:
        m = ep_meta[i]
        rm = m["rmssd"]
        if rm is None or not math.isfinite(rm):
            return None
        if m["rr_pairs"] < options.min_rmssd_pairs:
            return None
        art = m["rr_artifact"]
        if art is None or art > options.max_rr_artifact_fraction:
            return None
        if options.min_nn_coverage > 0:
            cov_v = m["nn_cov"]
            if cov_v is None or cov_v < options.min_nn_coverage:
                return None
        return rm

    def log_ratio(i: int) -> float | None:
        rm = qualified_rmssd(i)
        if rm is None or rm <= 0:
            return None
        if options.rmssd_requires_quiescence and not is_quiescent(i):
            return None
        sd = ep_meta[i]["sdnn"]
        if sd is None or not math.isfinite(sd) or sd <= 0:
            return None
        ratio = math.log(sd / rm)
        return ratio if math.isfinite(ratio) else None

    z_auto = _zfun([log_ratio(i) for i in pop_idx]) if options.autonomic_ratio_weight > 0 else (lambda _: 0.0)
    table = _transition_table(options)

    # Split into contiguous valid-HR runs matching Swift `labelsForValidRuns`.
    runs: list[list[int]] = []
    for i in pop_idx:
        if not runs or i != runs[-1][-1] + 1 or feats[runs[-1][-1]].end != feats[i].start:
            runs.append([])
        runs[-1].append(i)

    def build_run_emissions(indices: list[int]) -> list[dict[str, float]]:
        r_feats = [feats[i] for i in indices]
        local_hr = _local_hr_zscores(r_feats)
        out: list[dict[str, float]] = []
        for pos, i in enumerate(indices):
            f = feats[i]
            lhr = local_hr[pos]
            zv = z_var(f.hr_var)
            rz = ((f.hr - hr_med) / hr_scale) if (hr_med is not None and hr_scale is not None and f.hr is not None) else None
            gate = 0.0 if (f.hr_flat11 is None and options.missing_flatness_neutral) else (
                DEEP_GATE_SLOPE * max(0.0, pct_rank(f.hr_flat11) - DEEP_GATE_THRESHOLD)
            )
            awake_c = 0.8 * zv + 0.4 * lhr
            if is_quiescent(i):
                if options.quiet_wake_corroborated_v4:
                    rz_v = rz if rz is not None else 0.0
                    if rz_v > 1.4 and zv > 0.5:
                        awake_c = min(2.0, 0.8 * rz_v + 0.5 * zv)
                    elif lhr > 1.4 and zv > 0.8:
                        awake_c = min(1.8, 0.5 * lhr + 0.6 * zv)
                    else:
                        awake_c = min(0.0, awake_c)
                else:
                    awake_c = min(0.0, awake_c)
            em = {
                "deep": -1.1 * zv - 0.5 * z_move(f.move_frac) - gate + BASE_LOG_PRIOR["deep"],
                "rem": 0.6 * zv - 0.6 * z_move(f.move_frac) + 0.4 * lhr + BASE_LOG_PRIOR["rem"],
                "light": BASE_LOG_PRIOR["light"],
                "awake": 1.0 * z_move(f.move_frac) + awake_c + BASE_LOG_PRIOR["awake"],
            }
            prior = _cycle_prior(f.clock, math.inf)
            if options.rem_clock_prior_scale != 1.0:
                prior["rem"] *= options.rem_clock_prior_scale
            for st in STAGE_NAMES:
                em[st] += prior[st]
            if f.jerk_max > f.jerk_scale * JERK_FLOOR_GATE_MULT:
                em["awake"] += MOTION_GATE_BOOST
            dyn_f = ep_meta[i]["dyn_frac"]
            if dyn_f is not None and dyn_f >= 0.25:
                em["awake"] += MOTION_GATE_BOOST * 3.0
            if f.resp_reg is not None:
                val = z_resp(f.resp_reg)
                em["deep"] += RESP_WEIGHT * val
                em["rem"] -= RESP_WEIGHT * val
            if options.autonomic_ratio_weight > 0:
                lr = log_ratio(i)
                if lr is not None:
                    zr = max(-3.0, min(3.0, z_auto(lr)))
                    em["rem"] += options.autonomic_ratio_weight * zr
                    em["deep"] -= (2.0 / 3.0) * options.autonomic_ratio_weight * zr
            out.append(em)
        return out

    run_feats = [[feats[i] for i in run] for run in runs]
    run_ems = [build_run_emissions(run) for run in runs]
    prov = [_viterbi_with_table(rows, table) for rows in run_ems]
    origin: float | None = None
    if runs:
        onset = _sustained_sleep_onset(prov[0])
        if len(runs) == 1:
            origin = run_feats[0][onset if onset is not None else 0].minutes
        elif onset is not None and onset > 0 and "awake" in prov[0][:onset]:
            origin = run_feats[0][onset].minutes

    labels: list[str | None] = [None] * len(feats)
    for indices, r_feats, r_ems in zip(runs, run_feats, run_ems):
        em2 = []
        for f, row in zip(r_feats, r_ems):
            r = dict(row)
            since = f.minutes - origin if origin is not None else math.inf
            r["rem"] -= _rem_latency_guard(since)
            r["deep"] -= _deep_latency_guard(since)
            em2.append(r)
        r_labels = _viterbi_with_table(em2, table)
        for idx, f, lab in zip(indices, r_feats, r_labels):
            if origin is not None and f.minutes < origin:
                labels[idx] = "awake"
            else:
                labels[idx] = lab

    # Exact Swift state-3 sustained active up-run override (`SleepStager.swift:435-473`).
    if options.state3_wake_override:
        up_seconds_by_epoch: dict[int, int] = {}
        for sample in records.values():
            if sample.sleep_state != 3:
                continue
            ep_idx = (sample.unix - grid_start) // EPOCH_S
            if 0 <= ep_idx < len(feats) and feats[ep_idx].start <= sample.unix < (feats[ep_idx].end or 0):
                up_seconds_by_epoch[ep_idx] = up_seconds_by_epoch.get(ep_idx, 0) + 1
        up_epochs = [
            ((ep.end or ep.start) - ep.start > 0)
            and (up_seconds_by_epoch.get(idx, 0) / ((ep.end or ep.start) - ep.start) >= 0.8)
            for idx, ep in enumerate(feats)
        ]
        run_start: int | None = None
        for idx in range(len(up_epochs) + 1):
            is_up = idx < len(up_epochs) and up_epochs[idx]
            if is_up:
                if run_start is None:
                    run_start = idx
            elif run_start is not None:
                if idx - run_start >= 10:
                    for stage_idx in range(run_start, idx):
                        ep = feats[stage_idx]
                        dyn_f = ep_meta[stage_idx]["dyn_frac"] or 0.0
                        mv_f = ep.move_frac or 0.0
                        active = (
                            dyn_f >= 0.25
                            or mv_f >= 0.20
                            or ep.jerk_max > ep.jerk_scale * JERK_FLOOR_GATE_MULT
                        )
                        if active:
                            labels[stage_idx] = "awake"
                run_start = None

    segments: list[StageSegment] = []
    for epoch, label in zip(feats, labels):
        if label is None:
            continue
        stage = "wake" if label == "awake" else label
        seg_start = epoch.start
        seg_end = epoch.end
        assert seg_end is not None
        if segments and segments[-1].stage == stage and segments[-1].end_unix == seg_start:
            segments[-1].end_unix = seg_end
        else:
            segments.append(StageSegment(seg_start, seg_end, stage))

    result = SleepStaging(segments=segments, epochs=hr_epochs, hr_coverage=coverage, reason=coverage_reason)
    for segment in segments:
        minutes = segment.minutes
        if segment.stage == "deep":
            result.deep_min += minutes
        elif segment.stage == "light":
            result.light_min += minutes
        elif segment.stage == "rem":
            result.rem_min += minutes
        elif segment.stage == "wake":
            result.wake_min += minutes
    return result
