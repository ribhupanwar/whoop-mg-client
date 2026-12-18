# STRAP Sleep Intelligence: Maximum Accuracy Audit

Repository: ribhupanwar/whoop-mg-client
Audited commit: `08b718e9cc378b7b593070576f7382ca0363565f` (main)
Audit branch: `audit/sleep-maximum-accuracy` (regression tests only; no algorithm changes)
Related open drafts: #498 (respiration, low-HR RR coverage), #500 (nocturnal stress HRV, `SleepReport.stressSplit`)

## 1. Scope, method and limits

**Read in full:** `whoop/sleep_stage.py`, `whoop/sleep_analysis.py`, `whoop/health.py` (sleep detector, merge, coach, stress, recovery, respiration sections), `AGENTS.md`, `docs/ALGORITHM_FREEZE.md`, PR #498 and PR #500 metadata.

**Checked by execution (Python, in a sandbox, with the repo's exact formulas copied):** transition-matrix row sums, the 12-hour gate against a 13-hour run, the dual-band HR gate over 30–220 BPM, timezone-travel consistency, DST UTC shift, performance composition, and sleep-debt arithmetic. Results are in section 3. Each claim marked *reproduced* came from one of these runs.

**Not done, and not claimed:**

- I did not browse or check WHOOP patents, OpenStrap, NOOP, GGIR, HDCZA, YASA, Walch's staging papers or public PSG datasets. Literature points appear only where the repo's own docstrings cite them (Kitamura et al. 2016; Hirshkowitz et al. 2015; NOOP SleepStagerV2 as described in `sleep_stage.py`). Section 6 lists this as the first gap to close.
- No retained captures are in the repository, and I did not have any. Nothing here is a replay result. No accuracy, kappa or benchmark figure is reported, because none was measured.
- I did not read `records.py` (defines `V18Sample`), `metrics.py` (`hrv_from_rr`), `sleep_ai_max.py`, `sleep_ai_profile.py`, `sleep_neural_shadow.py`, `sleep_epoch_export.py`, the existing sleep test files, or the Swift sources under `ios/`. Callers of `detect_sleep`, `merge_nocturnal_periods` and `analyze_sleep` were not inspected, so findings that depend on caller wiring are labelled as such.
- Line numbers: the GitHub read API returned file bodies without line numbers. Findings cite the function and the exact expression instead. Each is findable by search on the audited commit.
- The test suite was written, not executed. See section 7.

## 2. Verified correct (no defect found)

- Transition rows in `sleep_stage.TRANSITION` each sum to 1.0 (checked). Awake→deep and awake→rem are hard zero, so a log penalty of −20.7 applies inside Viterbi. Whether that rule is physiologically right is a separate question (see F-10).
- Viterbi recurrence and backtracking in `_viterbi` are correct: the transition index is `log_transition[source][target]`, pointers are stored per target, and the final state is recovered correctly.
- `_sustained_sleep_onset` returns the start of the first run of 10 non-awake epochs (index arithmetic checked).
- Epoch grid is aligned to Unix seconds, so epoch alignment does not depend on timezone.
- The RSA band-to-bin conversion in `_resp_regularity` is correct: bin k maps to k/(count·0.25) Hz.
- `stage_sleep` refuses below 50 % HR coverage and returns a reason, so it does not fabricate an all-light night. This matches guardrail 3 in `ALGORITHM_FREEZE.md`.
- `sleep_debt` floors surplus at zero, and `sleep_coach` wraps negative bedtimes to the previous evening.

## 3. Findings

Severity reflects impact on what the app shows. Status is one of:

- **Reproduced**: observed by running the repo's formula.
- **Code-confirmed**: follows from reading the code, but no run was made.
- **Hypothesis**: depends on data or caller behaviour not verified here.

### 3.1 Confirmed defects

**F-01 · High · Reproduced · Consistency is timezone-dependent**

`sleep_analysis.sleep_consistency` and `_minutes_of_day` use `(unix // 60) % 1440`, which is UTC clock minutes. The comment says a fixed offset "shifts every night equally", which is true for the circular median but false for the outcome.

Evidence: 7 nights at 23:00 local (UTC−5, bed 04:00 UTC), then 7 nights at 23:00 local after an 8 h move (UTC+8, bed 15:00 UTC), same 8 h duration. Result: **50.0 %** consistency, where a correct local-time measure gives 100 %. A user who travels or crosses a DST boundary gets a lower score for an unchanged schedule. DST alone moves the UTC bed time by exactly 60 min, which sits on the ±60 min tolerance, so DST by itself is a boundary risk, not a certain failure.

Affected metrics: Sleep consistency, Sleep Performance (consistency is a component), the sleep-coach narrative.

Smallest permanent fix: compute bed and wake minute-of-day from local time using the per-night offset (pass a tz function or offset history from the caller). Add a regression test (provided, strict xfail: `test_consistency_survives_timezone_travel_with_identical_local_schedule`).

**F-02 · High · Reproduced by arithmetic · The 12-hour gate makes the 24-hour "Issue #126" protection unreachable**

In `detect_sleep`, the first gate is `if duration < min_sleep_s or duration > MAX_SLEEP_WINDOW_S: continue` with `MAX_SLEEP_WINDOW_S = 12 * 3600`. A raw quiet run longer than 12 h is discarded before any split or verification. The later check `if not (... <= 24 * 3600)` can only see verified windows, which are never longer than their run. So that check never changes an outcome.

Evidence: a 13 h run fails the first gate (checked). The code comment says "Genuine sleep can exceed 12 hours (Issue #126)", so the intent is clear and the implementation contradicts it.

Affected metrics: sleep duration, sleep need and debt, performance hours component, sleep staging coverage. Night-shift and long-recovery sleepers are most affected.

Smallest permanent fix: apply the 24 h cap at the first gate and keep the verified-window check. Needs a 13 h synthetic run test (not included: it requires a `V18Sample` fixture, which was not read). Before/after replay on a retained long night is required by guardrail 2.

**F-03 · Medium · Reproduced · The NOOP dual-band HR relaxation is inert**

`detect_sleep` sets `effective_threshold = min(primary_threshold, adaptive_threshold)`, where `primary = active_median − 5` and `adaptive = active_median × 1.05` (or `× 1.15` for deeply quiescent runs). For any active median ≥ 0, `active × m ≥ active − 5`, so the minimum is always `primary`. The relaxation never applies. Checked for 30–220 BPM. The same pattern appears in the `_split_run_at_hr_transitions` protection branch.

Affected metrics: sleep onset and run acceptance for motion-quiet, deeply still runs. The docs and README-level parity claims ("Motion-corroborated dual-band HR confirmation (NOOP P1)") overstate what runs.

Smallest permanent fix: this is a product decision, not a bug fix. Either remove the relaxation and its claim, or redesign it with replay evidence showing it helps. Changing the gate changes accepted sleep, so it needs before/after replay under the freeze guard. Locked in as a characterization test (`test_current_behaviour_dual_band_hr_relaxation_never_changes_the_gate`).

**F-04 · High · Code-confirmed (and pinned by test) · "Efficiency" is quiet fraction, so quiet wakefulness counts as sleep**

`analyze_sleep` sets `efficiency = Σ(quiet_fraction × duration) / Σ duration`, and `SleepPeriod.quiet_fraction` is the share of seconds with acceleration ≤ 0.08 g. A period that is still but awake scores 100 %. The docstring says this openly ("sustained quiet is scored as asleep"), so the issue is the label. Sleep efficiency in the clinical sense is asleep time over time in bed, and this app cannot measure asleep time directly.

Evidence: `analyze_sleep([], [SleepPeriod(quiet_fraction=1.0, ...)])` returns `efficiency_pct == 100.0` (pinned).

Affected metrics: Efficiency, Sleep Performance (efficiency is a component), any UI that labels this "efficiency".

Smallest permanent fix: rename the metric to something like "quiet time" for the UI, or change its definition with evidence. Do not keep the clinical label for a quiet-fraction value.

**F-05 · High · Reproduced · Sleep Performance changes for identical sleep**

`analyze_sleep` averages `components` built as hours-vs-need, efficiency, then consistency only if `≥ 2` nights exist, then `100 − stress.high_pct` only if a 7-day sleep baseline exists. The component set changes as history accumulates.

Evidence: the same 7 h sleep scores **88.8** with no history and **92.5** with three identical nights of history (checked, pinned as xfail).

Two more issues in the same composite. First, stress is an HRV property, not a sleep property, and it enters Sleep Performance as `100 − high_pct`. Second, the consistency component uses two nights in the minimum case, where consistency takes only the values 0, 50 or 100, so it is far too noisy to weigh equally.

Affected metrics: Sleep Performance (the headline sleep score), its day-to-day comparability.

Smallest permanent fix: use a fixed component set (missing components reported as unavailable, not dropped), remove stress from the sleep composite or report it separately, and require a minimum of about 7 nights before consistency is shown or scored. This changes the displayed score, so it needs owner review.

**F-06 · Medium · Code-confirmed · Quiet fraction and efficiency use observed rows, not elapsed seconds**

`SleepPeriod.quiet_fraction = quiet_seconds / max(1, len(verified_indices))`. `verified_indices` counts sample rows. Seconds with no sample (dropout, off-wrist) are missing from the denominator. A night with 30 % missing data gets its quiet fraction computed only over the 70 % observed. The short-resumption branch uses the same pattern.

Affected metrics: Efficiency, quiet fraction, every consumer of `quiet_fraction`.

Smallest permanent fix: divide by the verified duration in seconds (`verified_end − verified_start + 1`) and count missing seconds as not quiet, or report coverage alongside the fraction.

**F-07 · Medium · Code-confirmed · The sleep-cycle prior uses window fraction, while the latency guards use absolute minutes**

`_features` sets `clock = (epoch_start + 15 − start) / span`, a fraction of the whole detected window. `_cycle_prior` then uses `deep: 1.2 · max(0, 1 − clock / 0.55)` and `rem: 0.60 · clock`. The module docstring says "Deep/REM latency guards use absolute minutes from the run's onset, so a long window cannot stretch the first-REM guard", which the fraction-based prior does not follow.

Effect: a 10 h window stretches the deep prior across about 5.5 h of wall time, while a 6 h nap window compresses it. The prior depends on how long the detector's window is, which can include pre-sleep wake time.

Affected metrics: Deep and REM minutes, and the stage pattern across the night.

Smallest permanent fix: convert the cycle prior to minutes from sustained onset, matching the guards. Needs replay on retained nights before merge.

**F-08 · Medium · Code-confirmed (pinned) · Missing features are silently imputed**

Guardrail 3 says "Missing data shows as missing, never zero". The staging code does not follow it:

- `hr_flat11 is None` → `_percentile_rank` returns 0.5, so the deep gate adds `5 · (0.5 − 0.25) = 1.25` penalty. Missing flatness is therefore scored as "moderately active" for deep. Pinned by `test_current_behaviour_missing_flatness_gets_median_rank_penalty`.
- `hr_var is None` → `_zfun` returns 0.0, which is the population mean and so neutral.
- `resp_reg is None` → `z_resp` returns 0.0 and the RSA term is dropped with no record.

Affected metrics: Deep, REM and wake assignment for epochs without a full 11-minute HR window, which is common at the edges of the night.

Smallest permanent fix: have each emission term report "no evidence" (a neutral contribution applied to all stages equally) and track per-feature coverage in the output. Report staging confidence from that coverage.

**F-09 · Medium · Code-confirmed (structural) · Emission scores are heuristic log-scores, and the prior is counted twice**

`_stage_epochs` builds emissions from unscaled z-scores plus `BASE_LOG_PRIOR` for each stage, then runs Viterbi with a transition matrix that already encodes stationary stage frequencies. Adding a per-epoch log prior to the emission while the transition matrix carries the same stationary bias counts that bias twice. The emissions are not calibrated log-likelihoods, so the algorithm is best described as a MAP heuristic and not an HMM with validated emission distributions. The module docstring's "kappa ~0.1–0.4" figure is an external literature claim and is not reproduced here.

Affected metrics: Stage percentages (light is favoured, deep and REM under-weighted when features are weak).

Smallest permanent fix: remove the per-epoch prior from emissions (keep it only in the transition or as an explicit, validated term), or fit emissions on labelled data. Stage percentages should not ship as validated figures until this is resolved. Effect size not measured.

### 3.2 Unvalidated hypotheses (not confirmed, need captures or caller checks)

**H-01 · Potentially High · Hypothesis · Gravity jerks across dropouts and a zero-median scale**

In `_features`, jerk is computed between consecutive available gravity seconds in the list, so a multi-second dropout produces one jerk that spans the gap and is read as a per-second movement. Separately, `jerk_scale = median(all_jerks)`. If the accelerometer quantisation makes the median jerk exactly zero, `jerk_scale` becomes `1e-6`, and every nonzero jerk exceeds the move threshold. Both behaviours are plausible from the code. Neither has been seen in data here. Test: count epochs where `jerk_scale` falls back to `1e-6` on retained captures; check jerk spacing at dropouts.

**H-02 · Medium · Hypothesis · RR beat times are quantised to whole seconds before the RSA regularity feature**

`sleep_stage._features` keys `beats` by integer second, so each RR interval is placed on a 1 s grid before resampling at 4 Hz. Respiratory sinus arrhythmia runs at roughly 0.15–0.40 Hz, periods 2.5–6.7 s, so ±0.5 s timing error is a large share of each cycle. This will flatten the peakedness feature and reduce the `resp_reg` contribution. It overlaps #498 (respiration RR coverage), so the owner of #498 should decide whether this is fixed there or here. Test: simulate a sinusoidal RSA train, quantise to seconds, compare `_resp_regularity` against the unquantised value.

**H-03 · Medium · Hypothesis · Overnight sleep stays in `light` after waking, or stage percentages are biased by window edges**

Not tested. The deep and REM cycle prior (F-07) and the forced pre-onset awake label both depend on the detector's window edges, which are not validated against wake. Needs a window-edge test with known onset.

**H-04 · High if true · Hypothesis · Tomorrow's plan in last night's performance**

The `sleep_analysis` docstring defines need as "base + sleep debt + tomorrow's allowance". `sleep_coach` builds that need from `TOMORROW_EXTRA_H` (hard 0.5 h, rest 0.25 h). If the caller passes `SleepCoach.need_h` into `analyze_sleep`, last night's Performance depends on tomorrow's planned workout label, which is conceptually wrong. Verify the caller. If confirmed, Performance must use base need plus debt only.

**H-05 · Medium · Hypothesis · Daytime classification defaults to UTC**

`detect_sleep` and `merge_nocturnal_periods` take `tz_offset` defaulting to `timedelta(0)`. Daytime (08–22), nocturnal, WASO and lie-in gates all read local hour from that offset. Any caller that omits the offset classifies naps and morning sleep by UTC. Verify every call site passes the wearer's offset, and that the offset follows travel.

**H-06 · Medium · Hypothesis · `sleep_stress_split` depends on sample order**

`sleep_stress_split` iterates `samples` in the order given and concatenates RR intervals per 5-minute bucket before calling `hrv_from_rr`. If the caller does not sort by time, successive RR differences (RMSSD) are computed across shuffled beats. Overlaps #500, which proposes a `stressSplit` repair with timestamped rows. Defer to #500; add a sort or an explicit order contract there.

**H-07 · Performance · Estimate, not measured · `_resp_regularity` is a pure-Python DFT**

For each epoch, the RSA band is about 53 bins over 840 resampled samples, roughly 45 000 complex multiply-adds per epoch. An 8 h night has about 960 epochs, so about 43 million inner-loop iterations in pure Python. This estimate could be off by 2–5× either way. Measure before optimising. A precomputed cosine/sine table or a Goertzel pass would remove most of the cost without changing results.

### 3.3 Documentation and naming drift (low severity)

- **N-01:** The "5-minute" HR variability window is 330 s (±150 s around a 30 s epoch). The "11-minute" flatness window is 720 s (−330 s to +390 s).
- **N-02:** `_refine_overnight_onset` comments say the prefix is "before actigraphy onset", but the code uses the first 30 min after `start`.
- **N-03:** The `sleep_analysis` consistency tolerance is ±60 min for both bed and wake, and it is applied to 2-night samples where it is not meaningful (see F-05).

## 4. Affected metric map

| Metric | Findings |
|---|---|
| Sleep onset, duration, nights detected | F-02, F-03, H-05 |
| Efficiency / quiet fraction | F-04, F-06 |
| Consistency | F-01, N-03 |
| Sleep Performance | F-04, F-05, H-04 |
| Stage percentages (Light, Deep, REM, Awake) | F-07, F-08, F-09, H-01, H-02, H-03 |
| Sleep stress split | H-06 (defer to #500) |
| Respiratory rate during sleep | H-02 (overlap with #498), H-07 |
| Sleep debt and coaching | Verified correct arithmetic; H-04 |
| Naps versus overnight | H-05, F-02 (12 h cap) |

## 5. Items reviewed and deferred to other work

- **Respiratory rate (`resp_rate_from_rr`)** is in the respiration area of #498 and was not audited here, beyond H-02 (the staging consumer) and H-07 (performance).
- **`sleep_stress_split` repair** is in #500. H-06 is noted there and not repeated.
- **Morning metric publication, SQLite persistence, cache invalidation and UI sync** (items 12 in the request) were not inspected. The sources are not in `whoop/` as read; they are likely in `windows_bridge.py`, `console.py` or the Swift app. Not audited. Coverage gap.
- **Manual edits and End Sleep button** (item 10) were not inspected. Coverage gap.
- **Multi-night persistence and replay** (guardrail 4, 8) were not inspected. Any fix to F-01 through F-09 that changes stored results needs a versioned input fingerprint.

## 6. Recommended order of work

1. **Confirm H-04 and H-05 by caller search** (cheap, high impact). Their outcome decides whether Performance and naps are currently wrong in production.
2. **Fix F-02 (12 h gate) and F-01 (timezone consistency)** on separate PRs. Both are small, both have a clear intended behaviour, and both should come with before/after replay on retained nights.
3. **Decide F-03 and F-04 as product choices**: keep, redesign or relabel. Do not silently change the gate or the metric.
4. **Redesign F-05 (Performance composition)** with owner review, since it changes the headline score.
5. **Replay-validate F-07 through F-09** before any change to staging, since staging output is not validated against PSG.
6. **Run the literature and dataset comparison** (section 1, not done here) before any staging accuracy claim is made. Public PSG datasets with wrist actigraphy and HR are the appropriate benchmark, and results must be reported with their own confidence intervals.

## 7. Regression tests on this branch

File: `tests/test_sleep_maximum_accuracy_audit.py`.

- Strict `xfail` (pin confirmed defects; they become failures when fixed, which forces marker removal): `test_consistency_survives_timezone_travel_with_identical_local_schedule` (F-01), `test_performance_does_not_change_when_optional_components_become_available` (F-05).
- Passing structural checks: transition rows are distributions; awake cannot jump to deep or REM; sleep-debt floor and accumulation.
- Characterization, pinned as current behaviour and to be changed deliberately: `test_current_behaviour_dual_band_hr_relaxation_never_changes_the_gate` (F-03), `test_current_behaviour_quiet_wakefulness_scores_as_efficiency` (F-04), `test_current_behaviour_missing_flatness_gets_median_rank_penalty` (F-08).

**Not executed.** The authoring environment had no repository checkout and no network access from the shell, so the suite was not run against the repo. Before merging, run `pytest tests/test_sleep_maximum_accuracy_audit.py` and the existing sleep suites (`test_sleep_stage.py`, `test_sleep_analysis.py`, `test_sleep_bathroom_continuity.py`, `test_health.py`), plus the protocol and native checks AGENTS.md requires.

No freeze manifest, CI workflow, guard or protected test was modified. No algorithm threshold, weight or gate was changed. No captures, personal results or benchmark numbers were committed or fabricated.

## 8. Governance

Per `docs/ALGORITHM_FREEZE.md`, sleep is open to evidence-based change. Every behavioural fix above needs: retained-capture replay before and after, a stated effect on protected metrics (none of HRV, RHR, RR filtering, Recovery or historical steps are changed by any fix here), review, and an explicit owner decision for F-03, F-04 and F-05, which change user-visible meaning.

## Follow-up: Swift parity and CI-compatible regression

The audit originally inspected Python only. On main 08b718e, Swift SleepDetect.swift lines 106–117 already avoid the pre-split 12-hour rejection and lines 448–450 retain the 24-hour verified-window RTC guard. Swift has existing 13-hour regressions in SleepOvernightOnsetBoundaryTests.swift and SleepBathroomBreakMergingTests.swift. This draft aligns Python health.detect_sleep with that existing Swift behavior; the 12-hour reference constant is retained for compatibility, not used as an acceptance gate. The obsolete Python test that asserted a 12-hour ceiling is replaced by a constant-provenance check and an actual 13-hour detector regression. All new audit tests now use dependency-free unittest, which is what tests.yml executes. Timezone and variable-component behaviors remain explicit characterization tests, not claimed fixes.

Swift SleepSession.efficiencyPct computes asleepHours/timeInBedHours, unlike the Python proxy; SleepReport's legacy fallback still uses quiet fraction. Swift SleepReport.minutesOfDay uses Calendar.current, so the remaining risk is historical travel provenance, not UTC by default. NightSpan currently lacks timezone information. Swift's HR confirmation deliberately retains the stricter gate (SleepDetect.swift 143–146); relaxation requires real replay. Swift SleepStager.swift 623–624, 891–892 still applies a penalty to missing flatness, and 667–671, 907–909 use relative-window cycle priors. Their impact is not measured. No Swift scoring changes proposed here. Existing SPC2/legacy fallback requires separate call-site and real-night review. CI and retained-night replay remain required; no measured improvement claimed.
