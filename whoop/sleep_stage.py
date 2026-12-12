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
    autonomic_ratio_weight: float = 0.0
    quiet_wake_corroborated_v4: bool = False
    state3_wake_override: bool = False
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
            autonomic_ratio_weight=0.45,
            quiet_wake_corroborated_v4=True,
            state3_wake_override=True,
            min_nn_coverage=0.5,
            rmssd_requires_quiescence=True,
            light_to_rem_scale=0.5,
            rem_clock_prior_scale=0.5,
            deep_to_light_scale=0.75,
        )


def _transition_table(options: SleepStageShadowOptions) -> dict[str, dict[str, float]]:
    table = {src: dict(row) for src, row in TRANSITION.items()}
    if options.light_to_deep_scale != 1.0 or options.light_to_rem_scale != 1.0:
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
    last = max(STAGE_NAMES, key=lambda st: scores[st])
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
    """Shadow-mode four-stage sleep stager mirroring Swift `SleepStager.V2Options`.

    When `options` is None or all defaults, delegates directly to production `stage_sleep`.
    """
    if options is None or options == SleepStageShadowOptions():
        return stage_sleep(samples, period)

    start = period.start_unix
    end = period.end_unix + 1
    if end <= start:
        return SleepStaging(reason="empty sleep window")
    if end - start < EPOCH_S:
        return SleepStaging(reason=f"sleep window shorter than one {EPOCH_S} s epoch")

    ordered = sorted(samples, key=lambda s: s.unix)
    hr_sum: dict[int, float] = {}
    hr_count: dict[int, int] = {}
    gravity_sum: dict[int, list[float]] = {}
    rr_by_sec: dict[int, list[float]] = {}
    sec_dyn: dict[int, float] = {}
    sec_state3: dict[int, bool] = {}

    for sample in ordered:
        second = sample.unix
        if second < start - 420 or second >= end + 420:
            continue
        if 35 <= sample.heart_rate <= 220:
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
        if sample.dynamic_accel_g is not None and math.isfinite(sample.dynamic_accel_g):
            sec_dyn[second] = max(sec_dyn.get(second, 0.0), sample.dynamic_accel_g)
        if sample.sleep_state == 3:
            sec_state3[second] = True
        for rr in sample.rr_intervals_ms:
            if RR_MIN_MS <= rr <= RR_MAX_MS:
                rr_by_sec.setdefault(second, []).append(float(rr))

    sec_hr = {second: total / hr_count[second] for second, total in hr_sum.items()}
    sec_gravity = {
        second: (values[0] / values[3], values[1] / values[3], values[2] / values[3])
        for second, values in gravity_sum.items()
    }

    feats = _features(start, end, sec_hr, sec_gravity, rr_by_sec)
    in_win_hr = sum(1 for k in sec_hr if start <= k < end)
    hr_epochs = sum(1 for f in feats if f.hr is not None)
    coverage = in_win_hr / (end - start)
    coverage_reason = (
        f"heart rate covers {coverage * 100:.0f}% of the sleep window; "
        f"full-night scoring needs at least {MIN_HR_COVERAGE * 100:.0f}%"
    ) if coverage < MIN_HR_COVERAGE else None
    if coverage_reason is not None and hr_epochs < 120:
        return SleepStaging(epochs=hr_epochs, hr_coverage=coverage, reason=coverage_reason)

    ep_rmssd: list[float | None] = []
    ep_sdnn: list[float | None] = []
    ep_nn_cov: list[float | None] = []
    ep_dyn_frac: list[float | None] = []
    ep_state3: list[bool] = []
    for f in feats:
        e_end = f.end or (f.start + EPOCH_S)
        dyn_vals = [sec_dyn[t] for t in range(f.start, e_end) if t in sec_dyn]
        ep_dyn_frac.append(sum(1 for v in dyn_vals if v > 0.08) / len(dyn_vals) if dyn_vals else None)
        s3_cnt = sum(1 for t in range(f.start, e_end) if sec_state3.get(t, False))
        ep_state3.append(s3_cnt >= (e_end - f.start) / 2)

        w_lo, w_hi = f.start - 75, e_end + 75
        beats: list[float] = []
        raw_pairs: list[float] = []
        for t in range(w_lo, w_hi):
            for rr in rr_by_sec.get(t, ()):
                if beats:
                    diff = abs(rr - beats[-1])
                    if diff <= 250.0:
                        raw_pairs.append(rr - beats[-1])
                beats.append(rr)
        if len(beats) >= 20 and len(raw_pairs) >= 20:
            rmssd = math.sqrt(sum(d * d for d in raw_pairs) / len(raw_pairs))
            mean_rr = sum(beats) / len(beats)
            sdnn = math.sqrt(sum((b - mean_rr) ** 2 for b in beats) / len(beats))
            expected_beats = (f.hr / 60.0) * (w_hi - w_lo) if f.hr else 0.0
            nn_cov = (len(beats) / expected_beats) if expected_beats > 0 else 0.0
            ep_rmssd.append(rmssd)
            ep_sdnn.append(sdnn)
            ep_nn_cov.append(nn_cov)
        else:
            ep_rmssd.append(None)
            ep_sdnn.append(None)
            ep_nn_cov.append(None)

    pop_idx = [i for i, f in enumerate(feats) if f.hr is not None]
    if not pop_idx:
        return SleepStaging(epochs=0, hr_coverage=coverage, reason="staging produced no labels")

    pop_hrs = [feats[i].hr for i in pop_idx if feats[i].hr is not None]
    hr_med = statistics.median(pop_hrs)
    hr_mad = statistics.median([abs(x - hr_med) for x in pop_hrs])
    hr_scale = max(1.0, 1.4826 * hr_mad)

    local_hr = _local_hr_zscores(feats)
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
            return (lo + 0.5 * (hi - lo)) / len(flat_sorted)
        return bisect_right(flat_sorted, val) / len(flat_sorted)

    def is_quiescent(i: int) -> bool:
        return _motion_quiescent(feats[i]) and (ep_dyn_frac[i] is None or ep_dyn_frac[i] < 0.15)

    def log_ratio(i: int) -> float | None:
        rm, sd = ep_rmssd[i], ep_sdnn[i]
        if rm is None or sd is None or rm <= 0 or sd <= 0:
            return None
        if options.min_nn_coverage > 0 and (ep_nn_cov[i] or 0.0) < options.min_nn_coverage:
            return None
        if options.rmssd_requires_quiescence and not is_quiescent(i):
            return None
        return math.log(sd / rm)

    z_auto = _zfun([log_ratio(i) for i in pop_idx]) if options.autonomic_ratio_weight > 0 else (lambda _: 0.0)
    table = _transition_table(options)

    emissions: list[dict[str, float]] = []
    for i, f in enumerate(feats):
        lhr = local_hr[i]
        zv = z_var(f.hr_var)
        rz = ((f.hr - hr_med) / hr_scale) if f.hr is not None else 0.0
        gate = 0.0 if (f.hr_flat11 is None and options.missing_flatness_neutral) else (
            DEEP_GATE_SLOPE * max(0.0, pct_rank(f.hr_flat11) - DEEP_GATE_THRESHOLD)
        )
        awake_c = 0.8 * zv + 0.4 * lhr
        if is_quiescent(i):
            if options.quiet_wake_corroborated_v4:
                if rz > 1.4 and zv > 0.5:
                    awake_c = min(2.0, 0.8 * rz + 0.5 * zv)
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
        prior["rem"] *= options.rem_clock_prior_scale
        for st in STAGE_NAMES:
            em[st] += prior[st]
        if f.jerk_max > f.jerk_scale * JERK_FLOOR_GATE_MULT:
            em["awake"] += MOTION_GATE_BOOST
        if ep_dyn_frac[i] is not None and ep_dyn_frac[i] >= 0.25:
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
        emissions.append(em)

    # Split into contiguous valid-HR runs matching _labels_for_valid_runs
    runs: list[list[int]] = []
    for i in pop_idx:
        if not runs or i != runs[-1][-1] + 1 or feats[runs[-1][-1]].end != feats[i].start:
            runs.append([])
        runs[-1].append(i)

    run_feats = [[feats[i] for i in run] for run in runs]
    run_ems = [[emissions[i] for i in run] for run in runs]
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
            elif options.state3_wake_override and ep_state3[idx]:
                labels[idx] = "awake"
            else:
                labels[idx] = lab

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
