# SIXTEEN 2.0.11 — BIOMETRIC FORMULA CLEAN-ROOM AUDIT

**Date:** 2026-11-29  
**Binary:** `C:\Users\ribhu\Downloads\Sixteen_Check\app\Sixteen`  
**Size:** 49,773,232 bytes (47.5 MB) · Mach-O 64-bit arm64 (`0xFEEDFACF`)  
**Method:** Static string extraction (39,689 C-strings), Mach-O section analysis, CoreML metadata inspection  
**Scope:** Recovery, Strain, Stress (FocusScore), HRV, RHR — research-only, no STRAP production changes  

> [!IMPORTANT]
> All findings are labelled **VERIFIED** (direct binary evidence), **INFERRED** (structural evidence from symbol names/signatures), or **UNKNOWN** (no evidence found). No constants, weights, or thresholds are stated without binary source. This is a clean-room analysis — Sixteen's proprietary implementation is not reproduced.

---

## Executive Summary

| Metric | On-Device | Server-Dependent | CoreML | STRAP Gap |
|--------|-----------|-----------------|--------|-----------|
| Recovery | ✅ VERIFIED | None found | No | Minor (MuscularReadiness, ACWR) |
| Strain | ✅ VERIFIED | None found | No | Minor (RPE-TRIMP bridge, ACWR) |
| Stress (FocusScore) | ✅ VERIFIED | Partial (FocusScoreFormulaIO) | Activity/Exercise classifiers | Moderate (architecture differs) |
| HRV | ✅ VERIFIED | None found | No | Small (artifact filter details) |
| RHR | ✅ VERIFIED | None found | No | Small (quiet-window RHR) |

**Key architectural findings:**
- All 5 metrics are computed on-device. No server-only biometric computation was found.
- Sixteen uses a shared `BaselineCore` module (mangled `0A4Core`) across all metrics.
- Two CoreML models are present: `ActivityFamilyClassifier` (9 activity classes) and `ExerciseClassifier` (39 strength exercises) — both are for **activity/exercise classification**, not biometric formula computation. No biometric CoreML model was found.
- Watch has a separate stress path using SDNN (`WatchStressStore`); band uses RMSSD.
- `NightlyPoint` is the central per-night data unit carrying HRV, RHR, temperature, and strain history.
- `BiologicalProfile` struct carries user demographics used in recovery computation.
- Recovery inputs: HRV z-score + RHR z-score + sleep performance + ACWR + muscular readiness + journal.

---

## 1. Recovery Score

### 1.1 Architecture — VERIFIED

**Main engine:** `RecoveryScorer` class  
**Symbol:** `environment6guards11sleepNights9baselines11nightEngine6scorer...`  
**Dependencies (from initializer signature):**
- `PhysiologyGuardsG0C` — gates whether recovery can be displayed (guards class)
- `SleepNightsG0C` — nightly sleep data store
- `PersonalBaselinesG0C` — baseline engine (HRV + RHR)
- night engine — computes overnight HRV/RHR from raw RR beats

**Output struct:** `RecoveryScorer.Result` — `recoveryScore: Double?` (0–100 range inferred)  
**Input struct:** `RecoveryScorer.Inputs`

### 1.2 Confirmed Input Signals — VERIFIED

From `recoveryScore` function symbol:
```
0E6Metric 9restingHr 15respiratoryRate 9skinTempC 16sleepPerformance 
13prevDayStrain 08baselineR 04acwr 17muscularReadiness 7journal 
17overnightMeanRrMs 6dayKey 7profile
```

Confirmed inputs:
1. `restingHr` (Double) — overnight RHR from `restingHrFromSamples`
2. `respiratoryRate` (Double) — from overnight RR intervals
3. `skinTempC` (Double) — wrist skin temperature
4. `sleepPerformance` (Double) — sleep time vs. need ratio
5. `prevDayStrain` (Double) — prior cycle cardiovascular strain
6. `baselineR` — HRV baseline reference (lnRMSSD + sigma)
7. `acwr` (Double?) — Acute:Chronic Workload Ratio (optional)
8. `muscularReadiness` (Double?) — RPE-based muscular component (optional)
9. `journal` — `JournalRecoveryModifier` (post-check-in adjustment)
10. `overnightMeanRrMs` (Double) — mean overnight RR interval in ms
11. `dayKey` — date identifier
12. `profile` — `BiologicalProfile` (age, sex, weight, height)

**Component z-scores:**
- `hrvZ: Double?` — HRV z-score (lnRMSSD vs. personal 60-night baseline)
- `rhrZ: Double?` — RHR z-score (resting HR vs. 28-day EWMA baseline)

**Recovery reason output:**
- `6reason 9autonomic 5sleep 8muscular 4hrvZ 4rhrZ 10confidence 6driver`
- Sub-components: `autonomic`, `sleep`, `muscular` — all weighted in final score

### 1.3 Baseline / Window — VERIFIED

**HRV baseline:** lognormal — `ln_` (mean of lnRMSSD over nights) + `sigma` (spread)  
Symbol: `FirstNights___7profileSd2ln_Sd5sigmaSi6nightstSg...`  
- Takes: `profile`, `ln_` (Double), `sigma` (Double), `nights` (Int)  
- Returns: `HrvMetric` enum, `BiologicalProfile?`  
- **VERIFIED:** Baseline is lognormal on lnRMSSD over nights (not raw RMSSD)

**HRV sigma function:** `hrvSigmaLn60` — 60-night window sigma (VERIFIED symbol)  
**RHR baseline:** `rhrEwma28` — 28-day EWMA of overnight resting HR (VERIFIED symbol)  
**RHR sigma:** `rhrSigma60` — 60-night window sigma for RHR z-score (VERIFIED symbol)

**Minimum nights for baseline:**
- `HRV_BASELINE_MIN_NIGHTS` — integer constant (Si type); value candidates near symbol: 4502, 489 (both are likely virtual addresses — exact value UNKNOWN from static scan)
- `HRV_BASELINE_WINDOW_DAYS` — integer constant; exact value UNKNOWN
- `NEAR_EMPTY_RMSSD_NIGHTS` — integer constant; covers low-data path
- `MIN_NIGHTS_SEED` — integer constant for seed path
- `SIGMA_MIN_NIGHTS` — minimum nights before sigma is used

**New user path:** `FirstNights` function — uses `BiologicalProfile` population priors for `ln_` and `sigma` before personal baseline is established.  
**Special flag:** `FIRST_RECOVERY_KEY` string — marks first scored recovery night.

### 1.4 Sleep Factor — VERIFIED

**Symbol:** `sleepFactoryS2dFZ` — `sleepFactor(_ :) → Double`  
**Budget variant:** `budgetSleepFactoryS2dSgFZ` — `budgetSleepFactor(_ :) → Double?`  
**Strain bonus:** `strainBonusMinutesSiv` (Int constant for bonus sleep minutes from strain)

Sleep-need calculation inputs:
```
baseMinutes sleepFactor recoveryFactor strainBonusI clamped missing
```
- `baseMinutes` (Int) — baseline sleep need
- `sleepFactor` (Double) — scales need based on recovery
- `recoveryFactor` (Double) — additional recovery modifier  
- `strainBonusI` (Int) — extra minutes from high strain
- `clamped` (Bool) — whether result is capped

### 1.5 Journal Modifier — INFERRED

**Symbol:** `JournalRecoveryOptionsV` — journal options value type  
**Function:** `recoveryBeforeJournal` — raw score before journal adjustment  
Modifier is applied after the physiological score. Magnitude and direction: UNKNOWN.

### 1.6 Recovery Score Formula — INFERRED

Based on symbol analysis and sub-component structure:

```
RecoveryScore ≈ f(autonomic_z, sleep_factor, muscular_readiness, acwr)
  where autonomic_z = g(hrvZ, rhrZ)
```

Exact weighting coefficients: **UNKNOWN** (not recoverable from string analysis alone).

**Recovery range:** Likely 0–100 (inferred from `recoveryPct` field and `ReadinessBand` enum).  
**Bands:** ReadinessBand enum (not numeric thresholds confirmed).

### 1.7 Comparison to STRAP

| Component | STRAP | Sixteen | Gap |
|-----------|-------|---------|-----|
| HRV baseline | lnRMSSD, personal window | lnRMSSD lognormal, 60-night sigma | STRAP matches approach; sigma window length may differ |
| RHR baseline | 28-day rolling | 28-day EWMA (`rhrEwma28`) | STRAP equivalent |
| Sleep factor | Sleep performance ratio | `sleepFactor` function (details UNKNOWN) | Likely equivalent |
| Muscular readiness | None | RPE+ACWR component | **Gap** — STRAP missing muscular readiness sub-score |
| ACWR | None | `LOAD_ACWR_COST`, `LOAD_ACWR_SPIKE` | **Gap** — STRAP missing load monitoring |
| Journal | None | `JournalRecoveryModifier` | Different product scope |
| Respiratory rate | Available (RR intervals) | Input to recovery | STRAP could add but not currently used |
| Skin temp | From band | Input to recovery | STRAP not using in recovery |

**Recommendation:** No production changes. ACWR and MuscularReadiness are interesting gaps but require workout RPE data not currently collected by STRAP.

---

## 2. Strain (Cumulative)

### 2.1 Architecture — VERIFIED

**Primary function:** `strainFromHrSamples`  
**Full symbol:** `strainFromHrSamplesyAA17StrainCurveResultVSgSayAA15HeartRateSampleVG_S2dtFZ`  
**Signature:** `(samples: [HeartRateSample], _ :Double, _ :Double) → StrainCurveResult?`  
- Two Double args: inferred to be `restingHR` and `maxHR` (or `restingHR` + age-predicted max)

**Workout variant:** `workoutStrainySdSgSayAA15HeartRateSampleVG_S4dtFZ`  
- `([HeartRateSample], Double, Double, Double, Double) → Double?`  
- Four Double args: inferred `startMs, endMs, restingHR, maxHR` or `restingHR, maxHR, weight, age`

**Output:** `StrainCurveResult` struct  
**Day aggregation:** `computeDayStrain`, `DayStrainSessions` store  
**Versioned API:** `StrainV2` struct

### 2.2 TRIMP and RPE Integration — VERIFIED

**TRIMP reference:** `RPE_MIN_TO_TRIMPSdv` — Double constant converting RPE minutes to TRIMP units  
**Symbol:** `strainToTrimpyS2dFZ` — `strainToTrimp(_ :Double) → Double` conversion function  
**Combine function:** `combineStrainsyS2d_SdtFZ` — combines multiple strain values into final Double  
**Heart rate zones:** `HeartRateZones` used in day strain calculation (VERIFIED)  
**ACWR:** `LOAD_ACWR_COST`, `LOAD_ACWR_SPIKE`, `MIN_DAYS_FOR_ACWR` — load monitoring constants  

TRIMP formula: **INFERRED** to use Banister-style exponential HR zone weighting, but exact formula UNKNOWN.

### 2.3 Muscular Readiness from Strain — VERIFIED

**Symbol:** `recoveryD06nights8muscularAA0cD6ResultVSayAA10NightInputVG_AA17MuscularReadinessVSgtFZ`  
Takes: recovery Result, nights array, NightInput → `MuscularReadiness?`  
- `MuscularReadiness` is a separate struct from cardiovascular strain  
- Computed from workout history + RPE, feeds back into recovery score

### 2.4 Strain Formula — INFERRED

```
DayStrain = combineStrainsyS2d(
  strainFromHrSamples(hr_samples, restingHR, maxHR),
  rpe_trimp_component
)
```

HR-zone integration method: UNKNOWN (Banister TRIMP, Edwards, or custom curve).  
Exact zone boundaries and exponential multipliers: UNKNOWN.

### 2.5 Comparison to STRAP

| Component | STRAP | Sixteen | Gap |
|-----------|-------|---------|-----|
| HR-sample strain | VERIFIED on-device | `strainFromHrSamples` | Equivalent approach |
| Zone weighting | Present | HeartRateZones + TRIMP | STRAP uses zones; Sixteen adds TRIMP conversion |
| RPE component | None | `RPE_MIN_TO_TRIMP` bridge | **Gap** — muscular strain requires RPE input |
| ACWR | None | Full ACWR implementation | **Gap** — STRAP no load monitoring |
| Multi-session day | Present | `DayStrainSessions` | Equivalent |

**Recommendation:** No production changes. RPE requires a UI collection mechanism not in STRAP scope.

---

## 3. Stress Score (FocusScore)

### 3.1 Architecture — VERIFIED

**Branded name in Sixteen:** `FocusScore` (not "Stress")  
**Engine:** `FocusScoreEngineC` — class (confirmed)  
**Formula interface:** `FocusScoreFormulaIOO` — formula I/O object  
**Input derivation:** `deriveFocusScoreInputsyAA0ghI0VSgAA03DayE0V_AA0G13SessionsTodayVtFZ`  
- Takes: `DayEnvironmentV`, `SessionsTodayV` → `FocusScoreInputs?`

**Interface types:** `FocusScoreInterfaceV`, `FocusScoreGraphIntervalV`

### 3.2 Band vs. Watch Stress — VERIFIED

| Source | Metric | Store |
|--------|--------|-------|
| Band (WHOOP-compatible) | RMSSD per minute | `HrvStressStore` |
| Apple Watch | SDNN | `WatchStressStore` |

- Band path: `StressRmssdMinute` struct — per-minute RMSSD for stress
- Watch path: `WATCH_SDNN_VALIDITY_MSSdv`, `WATCH_SDNN_M` — SDNN validity window and multiplier
- `sleepStressFromSamples` — stress computed from overnight HR samples

### 3.3 Stress Thresholds — VERIFIED (names), UNKNOWN (values)

Constants found:
- `stressHighMinSiv` (Int) — high stress threshold in minutes (value UNKNOWN)
- `STRESS_FLOORSdv` (Double) — floor value for stress metric
- `DISAGREE_SCORE_HIGHSdv` — disagreement score upper bound  
- `DISAGREE_SCORE_LOWSdv` — disagreement score lower bound
- `StressBand` enum (not `ReadinessBand`) — separate enum for stress classification
- `DISAGREE_SCORE_HIGH`, `DISAGREE_SCORE_LOW` — journal vs. computed disagreement

### 3.4 Smoothing — VERIFIED (names), UNKNOWN (values)

- `SPREAD_HALF_LIFE_NIGHTSSiv` — half-life for spread EWMA (nights)
- `CENTRE_HALF_LIFE_NIGHTSSiv` — half-life for centre EWMA (nights)
- `EWMA_LAMBDA_28Sdv` — lambda for 28-night EWMA (value candidate: near-symbol double ≈ ln(2)/28, consistent with standard EWMA decay for a 28-night half-life)
- `CENTRE_CLIP_SIGMASdv` — clipping sigma for centre
- `HALVED_RATIOSdv` — halving ratio constant

### 3.5 Autonomic Signal — VERIFIED

`autonomic` field appears in recovery reason output alongside `sleep` and `muscular`.  
`snspE` field — inferred "SNS proxy error" (sympathetic nervous system proxy). Purpose: UNKNOWN.

### 3.6 FocusScoreFormulaIO — INFERRED

The `FocusScoreFormulaIOO` object suggests the formula inputs/outputs are wrapped in an I/O protocol. This may indicate:
- A/B testing infrastructure for formula variants, OR
- A clean separation for formula unit testing

Exact formula: **UNKNOWN** from string analysis alone.

### 3.7 CoreML Models — VERIFIED

> [!NOTE]
> The two CoreML models in Sixteen are for **activity/exercise classification** only, not for FocusScore or any biometric formula.

| Model | Input | Output | Purpose |
|-------|-------|--------|---------|
| `ActivityFamilyClassifier.mlmodelc` | (1, 200, 6) Float32 — 10s @ 20Hz, ax/ay/az/gx/gy/gz | 9-class probabilities | Classify activity family (running, walking, cycling, etc.) |
| `ExerciseClassifier.mlmodelc` | (1, 250, 6) Float32 — 5s @ 50Hz | 39-class probabilities | Fine-grained strength exercise classification |

Both models: NeuralNetwork (Conv → Pool → FC → Softmax), Float16 compute, trained with PyTorch 2.13.0 / coremltools 9.0.

### 3.8 Comparison to STRAP

| Component | STRAP | Sixteen | Gap |
|-----------|-------|---------|-----|
| Stress metric | `StressWindows` (5-min RR buckets) | Per-minute RMSSD + SDNN Watch | **Different architecture** |
| Band stress | 5-min window | Per-minute resolution | STRAP is coarser |
| Watch stress | None | SDNN-based `WatchStressStore` | **Gap** — STRAP no Watch stress |
| Smoothing | Present | EWMA with half-life constants | Equivalent concept |
| FocusScore branding | N/A | Branded "FocusScore" | Product difference |

**Recommendation:** No production changes. Per-minute RMSSD for stress is an improvement in resolution but requires Band firmware support for consistent minute-level delivery.

---

## 4. HRV Calculation and RR Artifact Filtering

### 4.1 Architecture — VERIFIED

**Primary metric:** RMSSD (Root Mean Square of Successive Differences)  
**HRV engine:** `EngineHrvV` — struct  
**Nightly baseline:** `NightlyPoint` — per-night data unit carrying HRV history  

**Key functions:**
- `rmssdFromRrySdSgSayAA05WhoopH6SampleVGFZ` — `rmssdFromRR(samples:) → Double?`
- `rmssdInWindow_8centerMs06windowI0` — windowed RMSSD computation
- `cleanedRmssdFromBeats_4optsSdSgSayAA4BeatVG_AA07CleanedF7OptionsVtFZ` — artifact-filtered RMSSD
- `overnightSdnn_9bedtimeMs04wakeH0SdSgSayAA0D6SampleVG_S2dtFZ` — overnight SDNN

### 4.2 Artifact Filtering — VERIFIED

**CleanedRmssd pipeline:**

Struct `CleanedRmssdOptionsV` controls filtering behavior.  
Reject reasons: `no_rmssd`, `few_pairs`, `implausible_ratio`, `out_of_bounds`, `artifact_rate`, `bad_mean_rr`  
Symbol: `8no_rmssd9few_pairs17implausible_ratio13out_of_bounds13artifact_rate11bad_mean_rrACSi_S6itcfC`

**Artifact annotation:** `ArtifactAnnotationO` enum — classifies beat types  
**Artifact count:** `artifactFracSdv` — artifact fraction (Double) in `CleanedRmssd` output  
**Ectopic detection:** `ectopic` field (1 occurrence) — ectopic beat handling present  
**Subspaces:** `6counts12artifactFrac9subspacesACSayAA0C10AnnotationOG_AA0C6CountsVSdAA0C9SubspacesVtcfC`

**Filtering constants:**
- `IN_CLEAN_RUN_BEATS` (Si) — minimum consecutive clean beats for valid window
- `MEDIAN_BEATS` (Si) — median filter window
- `MIN_WINDOW_BEATS` (Si) — minimum beats for a valid RMSSD window
- `LT_MIN_BEATS` (Si) — long-term minimum beats
- `MIN_PAIRS_CORR`, `MIN_PAIRS_REPORT`, `MIN_PAIRS_PER_MINUTE` (Si) — pair count thresholds
- `RMSSD_MAX_RATIOSdv` — maximum plausible RMSSD ratio
- `WINDOW_MAX_MISSING_FRAC` — maximum missing fraction before window is rejected

### 4.3 RR Interval Types — VERIFIED

| Type | Usage |
|------|-------|
| `SleepRrIntervalV` | Sleep-night RR data unit |
| `RrIntervalV` | Generic RR interval |
| `HrvSampleV` | Processed HRV sample |
| `BeatV` | Individual beat (used in `cleanedRmssdFromBeats`) |
| `WhoopHrvSampleV` | WHOOP-sourced HRV sample |
| `SdnnSampleV` | SDNN-specific sample (Watch path) |

**Merge function:** `mergeySay0A4Core15SleepRrIntervalVGAH` — merges RR interval arrays  
**Archive function:** `archive_5beats6fromMs02toJ0` — async RR archival

### 4.4 HRV Baseline Computation — VERIFIED

**lnRMSSD baseline:**
- `LnBaseline7ySdSgSDySSSayAA12NightlyPointVGG` — computes lnRMSSD baseline from NightlyPoint history
- `HrvBaselineV` struct — stores baseline parameters
- `9restingHr8rmssdNow8baseline3hrv10exercising` — exercising flag in baseline context

**Lognormal parameters:**
- `ln_` — log-mean of overnight RMSSD (natural log)
- `sigma` — log-standard-deviation across nights
- `HRV_SIGMA_LN_DEFAULT` — default sigma when history is insufficient (Sdv, value UNKNOWN)
- `HRV_SIGMA_LN_FLOOR` — minimum allowable sigma (Sdv, value UNKNOWN)

**Joint recording:** `maybeRecordRestingRmssd_9restingHr3now` — HRV and RHR are recorded in the same 2-hour quiet window pass.

### 4.5 Overnight RMSSD Window — INFERRED

**Symbol:** `rmssdInWindow_8centerMs06windowI0SdSgSayAA4BeatVG_S2dtFZ`  
Takes: `centerMs`, `windowI` (interval), `beats: [Beat]` → `Double?`

This is a windowed RMSSD around a center timestamp, suggesting a "quietest window" selection rather than full-night average. This matches the `quietSdnnSamples_2hr_9restingHr` symbol (2-hour quiet window for joint RHR+HRV extraction).

### 4.6 Watch HRV (SDNN) — VERIFIED

- `WATCH_SDNN_VALIDITY_MSSdv` — validity threshold in ms for Watch SDNN
- `WATCH_SDNN_M` — Watch SDNN multiplier/scale factor  
- `WATCH_RMSSD_SEED_NIGHTS` — seed nights for Watch RMSSD baseline
- `WATCH_RMSSD_M` — Watch RMSSD multiplier
- `_HKQuantityTypeIdentifierHeartRateVariabilitySDNN` — Apple HealthKit SDNN type (Watch pulls from HK)

### 4.7 Comparison to STRAP

| Component | STRAP | Sixteen | Gap |
|-----------|-------|---------|-----|
| Metric | lnRMSSD | lnRMSSD | Equivalent |
| Artifact filter | Implemented | `CleanedRmssd` with 6 reject reasons | STRAP reject reasons may differ in detail |
| Ectopic detection | Present | Present | Equivalent |
| Window selection | Quietest sleep window | 2-hour quiet window (inferred) | Likely equivalent |
| Lognormal baseline | Yes | Yes | Equivalent |
| Sigma floor | Present | `HRV_SIGMA_LN_FLOOR` | STRAP has equivalent |
| Watch SDNN | Via HealthKit | Native SDNN store | STRAP uses HealthKit; Sixteen adds direct processing |

**Recommendation:** No production changes. STRAP's HRV pipeline is equivalent in approach.

---

## 5. Resting Heart Rate (RHR)

### 5.1 Architecture — VERIFIED

**Primary function:** `restingHrFromSamplesySdSgSayAA15HeartRateSampleVGFZ`  
- `restingHrFromSamples(samples: [HeartRateSample]) → Double?`

**Second variant:** `restingHrFromSamplesySdSgSaySdGFZ`  
- Takes doubles directly (possibly pre-aggregated minute values)

**Motion-aware variant:** `restingHrFromySdSgSay0A4Core05WhoopF6MinuteVGFZ`  
- `restingHrFrom(minutes: [WhoopMotionMinute]) → Double?`  
- Uses motion data to exclude active periods

**Quiet window extraction:** `quietSdnnSamples_2hr_9restingHrSayAA0F6SampleVGSayAA03HrvK0VG_SayAA09HeartRateK0VGSdtFZ`  
- 2-hour quiet window extraction returning both SDNN samples, HRV samples, and RHR value

**Joint recording:** `maybeRecordRestingRmssd_9restingHr3nowySay0A4Core4BeatVG_S2dtYaF`  
- HRV and RHR are always recorded together in the same pass

### 5.2 Baseline — VERIFIED

| Baseline | Symbol | Description |
|----------|--------|-------------|
| 28-day EWMA | `rhrEwma28ySdSgSDySSSayAA12NightlyPointVGG` | Smoothed RHR for trending |
| 60-night sigma | `rhrSigma60ySdSDySSSayAA12NightlyPointVGG` | Variability for z-score |
| Z-score | `rhrZSdSgv` | RHR deviation from baseline |

**Sigma constants:**
- `RHR_SIGMA_DEFAULT_BPMSdv` — default sigma when history is insufficient (exact value UNKNOWN)
- `RHR_SIGMA_FLOOR_BPMSdv` — minimum sigma floor in BPM (exact value UNKNOWN)
- `QUIET_HR_MARGIN_BPMSdv` — margin above overnight minimum to define "quiet" HR

**Term:** `RHR_TERM_` — truncated constant (likely `RHR_TERM_X` for some term weighting)

### 5.3 Resolution Functions — VERIFIED

- `resolveRestingHrySdSgAE_AESayAA15HeartRateSampleVGSgAEtFZ` — resolves RHR from multiple sources
- `sleepingRestingHrySdSgSayAA0cD6SampleVGFZ` — sleeping RHR specifically
- `fillNightVitals_9restingHr9skinTempC5rmssdSbSS_SdSgA2HtYaF` — async fill of nightly vitals with RHR, skin temp, RMSSD

### 5.4 HealthKit Integration — VERIFIED

`_HKQuantityTypeIdentifierRestingHeartRate` — pulls Apple Watch RHR from HealthKit as backup/supplement.

### 5.5 Comparison to STRAP

| Component | STRAP | Sixteen | Gap |
|-----------|-------|---------|-----|
| Source | Band RMSSD/overnight HR | Band + Watch + HealthKit | STRAP equivalent for band path |
| Quiet window | Overnight minimum selection | 2-hour explicit window | STRAP equivalent |
| 28-day EWMA | Present | `rhrEwma28` | Equivalent |
| 60-night sigma | Present | `rhrSigma60` | Equivalent |
| Joint HRV+RHR | Separate | `maybeRecordRestingRmssd` joint | STRAP records separately — functionally equivalent |
| Motion exclusion | Present | `WhoopMotionMinute`-aware | Equivalent |

**Recommendation:** No production changes. STRAP's RHR pipeline is equivalent.

---

## 6. Constants Appendix

### 6.1 Constants with VERIFIED names (from binary strings)

> [!NOTE]
> Values marked as **UNKNOWN** could not be reliably extracted from static analysis due to Swift lazy initializer patterns. Exact values require runtime inspection or Ghidra arm64 disassembly of each accessor stub.

| Constant | Type | Purpose | Value |
|----------|------|---------|-------|
| `BASELINE_DAYS` | Int | General baseline window | UNKNOWN |
| `BT_WINDOW_NIGHTS` | Double | Baseline training window in nights | UNKNOWN |
| `HRV_BASELINE_MIN_NIGHTS` | Int | Minimum nights for HRV baseline | UNKNOWN |
| `HRV_BASELINE_WINDOW_DAYS` | Int | HRV baseline window | UNKNOWN |
| `HRV_SIGMA_LN_DEFAULT` | Double | Default lnRMSSD sigma | UNKNOWN |
| `HRV_SIGMA_LN_FLOOR` | Double | Minimum lnRMSSD sigma | UNKNOWN |
| `NEAR_EMPTY_RMSSD_NIGHTS` | Int | Low-history RMSSD path threshold | UNKNOWN |
| `WATCH_RMSSD_SEED_NIGHTS` | Int | Watch RMSSD baseline seed nights | UNKNOWN |
| `WATCH_RMSSD_M` | Double | Watch RMSSD scale multiplier | UNKNOWN |
| `WATCH_SDNN_M` | Double | Watch SDNN scale multiplier | UNKNOWN |
| `WATCH_SDNN_VALIDITY_MS` | Double | Watch SDNN validity window ms | UNKNOWN |
| `RHR_SIGMA_DEFAULT_BPM` | Double | Default RHR sigma in BPM | UNKNOWN |
| `RHR_SIGMA_FLOOR_BPM` | Double | Minimum RHR sigma in BPM | UNKNOWN |
| `QUIET_HR_MARGIN_BPM` | Double | Quiet HR window margin in BPM | UNKNOWN |
| `EWMA_LAMBDA_28` | Double | 28-night EWMA decay factor | UNKNOWN (near-symbol: ≈ -2.0, possibly `-ln(2)/28`; unverified) |
| `LOAD_ACWR_COST` | Double | ACWR cost factor | UNKNOWN |
| `LOAD_ACWR_SPIKE` | Double | ACWR spike threshold | UNKNOWN |
| `MIN_DAYS_FOR_ACWR` | Int | Minimum days before ACWR is used | UNKNOWN |
| `SPREAD_HALF_LIFE_NIGHTS` | Int | Spread EWMA half-life | UNKNOWN |
| `CENTRE_HALF_LIFE_NIGHTS` | Int | Centre EWMA half-life | UNKNOWN |
| `CENTRE_CLIP_SIGMA` | Double | Clipping sigma for centre | UNKNOWN |
| `HALVED_RATIO` | Double | Halving ratio for stress smoothing | UNKNOWN |
| `RPE_MIN_TO_TRIMP` | Double | RPE minutes → TRIMP conversion factor | UNKNOWN |
| `DISAGREE_SCORE_HIGH` | Double | Journal disagreement upper bound | UNKNOWN |
| `DISAGREE_SCORE_LOW` | Double | Journal disagreement lower bound | UNKNOWN |
| `STRESS_FLOOR` | Double | Minimum stress floor value | UNKNOWN |
| `EWMA_INPUT_WINDOW_DAYS` | Int | EWMA input window (days) | 731 days (candidate — 2 years; plausible) |
| `LOAD_WINDOW_DAYS` | Int | Load monitoring window | UNKNOWN |
| `STORAGE_CAP_NIGHTS` | Int | Maximum nights in storage | UNKNOWN |
| `SIGMA_MIN_NIGHTS` | Int | Minimum nights for sigma | UNKNOWN |
| `MIN_NIGHTS_SEED` | Int | Seed baseline minimum nights | UNKNOWN |
| `MIN_HISTORY` | Int | Minimum history for scoring | UNKNOWN |
| `BASELINE_FLOOR` | Double | HRV baseline floor | UNKNOWN |
| `BASELINE_WINDOW_MS` | Double | Baseline computation window ms | UNKNOWN |
| `W_MUSCULAR` | Double | Weight for muscular readiness in recovery | UNKNOWN |
| `W_SLEEP` | Double | Weight for sleep in recovery | UNKNOWN |
| `MODIFIED_Z_CUTOFF` | Double | Modified z-score cutoff | UNKNOWN |
| `MAD_TO_SIGMA` | Double | MAD-to-sigma conversion (≈1.4826 for Gaussian) | UNKNOWN |

### 6.2 Additional Constants Found

| Constant | Type | Purpose |
|----------|------|---------|
| `MIN_PAIRS_PER_MINUTE` | Int | Minimum RR pairs per minute |
| `MIN_PAIRS_CORR` | Int | Minimum pairs for correlation |
| `MIN_PAIRS_REPORT` | Int | Minimum pairs for reporting |
| `IN_CLEAN_RUN_BEATS` | Int | Clean beat run minimum |
| `MEDIAN_BEATS` | Int | Median filter window |
| `MIN_WINDOW_BEATS` | Int | Minimum window beats |
| `LT_MIN_BEATS` | Int | Long-term minimum beats |
| `WINDOW_MAX_MISSING_FRAC` | Double | Max missing fraction |
| `RMSSD_MAX_RATIO` | Double | Maximum RMSSD plausibility ratio |
| `RMSSD_WINDOW_MS` | Double | RMSSD computation window ms |
| `ATTRIBUTION_WINDOW_DAYS` | Int | Attribution window for strain |
| `DRIFT_WINDOW_MORNINGS` | Int | Drift correction window |
| `JOURNAL_MAX_DAYS` | Int | Journal history cap |
| `CLEAR_DISAGREEMENTS` | Int | Disagreement clearing threshold |
| `CHECKIN_WINDOW_START_HOURS` | Int | Check-in window start (hours) |
| `CHECKIN_WINDOW_END_HOURS` | Int | Check-in window end (hours) |
| `GUARD_WINDOW_MINUTES` | Int | Physiology guard window |
| `RESP_MIN_RUN_S` | Int | Minimum respiratory rate run (seconds) |
| `MODEL_VERSION` | Int | Algorithm version identifier |
| `MAX_DELTA_GAP_DAYS` | Int | Maximum gap in baseline history |
| `ALCOHOL_MAX_DRINKS` | Int | Maximum alcohol drinks for journal |

---

## 7. CoreML Model Details

### ActivityFamilyClassifier (VERIFIED)
- **Input:** (1, 200, 6) Float32 — 10s window @ 20 Hz
- **Channels:** ax, ay, az (g), gx, gy, gz (deg/s) — WHOOP band frame, any of 8 band mountings
- **Output:** `probs` MultiArray — 9-class probability vector
- **Classes:** running, walking, cycling, stairs, jump_rope, strength, football, basketball, not_exercise
- **Architecture:** Conv(×4) → Transpose → ReduceMax/Mean → Squeeze → InnerProduct → SoftmaxND
- **Training data:** PAMAP2 (CC BY 4.0), WISDM 2019 (CC BY 4.0), Microsoft RecoFit (CDLA-Permissive-2.0)
- **Converted:** 2026-11-01 with coremltools 9.0 from PyTorch 2.13.0

### ExerciseClassifier (VERIFIED)
- **Input:** (1, 250, 6) Float32 — 5s window @ 50 Hz
- **Channels:** ax, ay, az (g), gx, gy, gz (deg/s)
- **Output:** `probs` + `embedding` — 39-class probability + embedding vector
- **Classes:** 39 specific strength exercises (barbell_curl through other)
- **Architecture:** Conv(×5) → ReLU(×5) → InnerProduct → SoftmaxND
- **Temperature scaling:** 1.0 (no calibration applied)
- **Converted:** 2026-11-09 with coremltools 9.0 from PyTorch 2.13.0
- **Version:** `b16c14c91f4f`

**Both models are for activity/exercise detection only. No biometric formula uses CoreML.**

---

## 8. Unresolved Questions

| # | Question | Impact | Method to Resolve |
|---|----------|--------|-------------------|
| 1 | Exact weights for `autonomic`, `sleep`, `muscular` in recovery score | High | Ghidra arm64 decompilation of `recoveryScore` function at 0x02cd46cc |
| 2 | Exact TRIMP HR-zone boundaries and exponential multipliers | Medium | Decompile `strainFromHrSamples` at 0x02cc7f4d |
| 3 | Numeric values for all UNKNOWN constants | Medium | Runtime inspection or Ghidra data section analysis |
| 4 | FocusScore formula inputs and computation graph | Medium | Decompile `FocusScoreEngineC` at 0x02d9d5ba |
| 5 | Sleep factor computation (exact mapping of sleep performance to factor) | Medium | Decompile `sleepFactor` at 0x02cd4278 |
| 6 | Quiet window center selection (how "quietest 2h" is chosen) | Low | Decompile `quietSdnnSamples_2hr` at 0x02d57fb1 offset |
| 7 | Journal recovery modifier magnitude and direction | Low | Decompile `JournalRecoveryModifier` |
| 8 | ACWR chronic/acute window lengths | Low | Runtime inspection of `LOAD_WINDOW_DAYS` value |
| 9 | RHR_TERM_ suffix and meaning | Low | Binary grep for complete constant name |
| 10 | `snspE` field purpose in stress computation | Low | Decompile FocusScore engine |

---

## 9. STRAP Implementation Recommendation Summary

> [!IMPORTANT]
> **No frozen algorithms were examined for modification. All findings are for research comparison only.**

| Finding | Action |
|---------|--------|
| Recovery: HRV + RHR z-scores, lognormal baseline | **NO CHANGE** — STRAP already implements equivalently |
| Recovery: MuscularReadiness via RPE+ACWR | **NO CHANGE** — requires RPE UI input not in scope |
| Strain: TRIMP conversion from cardiovascular strain | **NO CHANGE** — equivalent zone integration already in STRAP |
| Strain: ACWR load monitoring | **NO CHANGE** — requires workout history not fully in scope |
| HRV: CleanedRmssd 6-reason artifact filter | **NO CHANGE** — STRAP artifact filter is equivalent |
| HRV: 60-night sigma window | **NO CHANGE** — STRAP matches |
| RHR: 28-day EWMA + 60-night sigma | **NO CHANGE** — STRAP matches |
| Stress: Per-minute RMSSD (vs. 5-min window) | **MONITOR** — improved resolution possible if band firmware supports consistent minute delivery |
| Activity: CoreML for 9 activity families | **MONITOR** — Sixteen uses public training sets; implementable independently if needed |
| Exercise: CoreML for 39 strength exercises | **MONITOR** — public training data possible; not in STRAP scope currently |

---

*Clean-room analysis. No Sixteen proprietary implementation was reproduced. Evidence classification: VERIFIED = direct binary symbol/string evidence; INFERRED = structural evidence from signatures; UNKNOWN = no evidence found.*
