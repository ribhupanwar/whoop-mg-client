# STRAP Activity Intelligence — Phase 105–130 Research & Integration Report

**Date:** 2026-12-16
**Branch / PR:** `feat/firmware-motion-decoder-integration-20261216` ([PR #651](https://github.com/ribhupanwar/whoop-mg-client/pull/651))
**Scope:** Hierarchical exercise recognition (`62-D` coordinate-free & `65-D` hybrid invariants), phase-split `RepEvent` with alternating unilateral dwell detection & `<1.8s` bounce octave guard, `MIXED_HIIT` + real-data non-workout artifact guards, delayed R21/R22 provenance upgrades, deleted-session immunity, and real `MM-Fit` (`n=752`), `MHEALTH`, `RecoFit`, `DSADS`, and STRAP archive validation.

---

## 1. Implemented Capabilities

1. **Hierarchical & Wrist-Mount-Normalized Classification (`whoop/gym_exercise_intelligence.py`, `ios/Strap/Analysis/GymExerciseIntelligence.swift`)**
   - Added `ExerciseFamily` (`press`, `lower_hinge`, `rotational_isolation`, `unknown`) and `exercise_family` / `.family`.
   - Added coordinate-free `embed_canonical_hierarchical_62d` / `embedCanonicalHierarchical62D` (left/right mirror `cos > 0.995` & 90° mount-invariant) and `embed_hybrid_65d` / `embedHybrid65D` (+9 gravity-relative skewness, tilt sweep, vertical jerk ratio, early/late energy ratio, planar angular arc fraction, axial twist ratio, linear-to-rotational ratio, positive/negative impulse asymmetry, `0.5s` accel envelope autocorrelation).
   - Added bottom-up hierarchical scorer `score_hierarchical_model` / `scoreHierarchicalModel` and shadow classifier `classify_hierarchical_shadow_65d` / `classifyHierarchicalShadow65D` wired onto `ExerciseSetSegment` (`shadow_family`, `shadow_hierarchical_exercise`, `shadow_hierarchical_confidence`, with `decodeIfPresent` legacy SQLite safety).

2. **Phase-Split `RepEvent`, Unilateral Alternating Support, & Octave Bounce Guard (`whoop/gym_exercise_intelligence.py`, `ios/Strap/Analysis/GymExerciseIntelligence.swift`)**
   - Exposed `concentric_s` (`peak_s - onset_s`) & `eccentric_s` (`completion_s - peak_s`) on `RepEvent`.
   - Restricted 10 Hz ACF `2*lag` harmonic promotion strictly to half-period bounces `< 1.8s` (`lag < 18`, `>= 0.82 * acf[best]`), eliminating `2.0–3.5s` false half-counting while still suppressing double bounces.
   - Added `unilateral_alternating` dwell detection (`duty < 0.55`, `mean_gap >= 0.85s`) alongside exact single-arm physical repetition counts.

3. **Continuous Sports (`MIXED_HIIT`), Artifact Guards, Delayed Provenance Upgrade, & Deleted Immunity (`whoop/continuous_activity_intelligence.py`, `ios/Strap/Analysis/ContinuousActivityIntelligence.swift`, `ios/Strap/Band/HistoryDatabase.swift`, `ios/Strap/AppStore.swift`)**
   - Added `SportKind.MIXED_HIIT` / `.mixedHIIT` (activated at `>= 140 bpm` + `>= 35 bpm` HR lift + bursts/orientation shifts, without fragmenting moderate-HR strength sets).
   - Added verified non-IMU sedentary/low-confidence artifact guards (`low_dyn_non_step`, `low_hr_low_conf_brief`), dropping `2` false-positive detections on the `Dec 12–13 27h` capture (`11 -> 9`) while preserving `11/11` real workouts and `0` sleep FPs.
   - Added `r21Primary > r22Tag6Fallback > unavailable` provenance precedence in `HistoryDatabase.persistContinuousWorkouts` so delayed backfill R21/R22 evidence refines prior `V18_ONLY` sessions.
   - Added deleted-session tolerance (`<= 60s` around `deletedDetectedStartTimes()`) in `AppStore.syncContinuousDetectedActivities` so deleted workouts stay deleted across sync, backfill, or boundary shifts. Unvalidated multi-sport & gym classifications remain **shadow-only**.

---

## 2. Before vs. After Real-World Benchmark Results (Synthetic Reported Separately)

| Dataset | Before (Phase 85–104 `56-D`) | After (Phase 105–130 `65-D` + Hierarchical/RepV2) |
|---|---|---|
| **MHEALTH (`subj 8–10` untouched, `n=188+6`)** | Forced `86.7%`, Gated `91.8%` @ `84.6%` cov, Unk `5/6` | **Forced `170/188 (90.4%)`**, **Gated `154/163 (94.5%)` @ `86.7%` cov**, **Unk `6/6 (100.0%)`** |
| **MM-Fit (`w00–w12` 13 subj, `n=752` sets)** | Not yet recovered | **LOSO `654/752 (87.0%)`**, **Family `685/752 (91.1%)`**, Left->Right `62-D` `133/173 (76.9%)`, 9-exercise `Rep MAE 1.10` (`82.6% ±1`, `n=684`) |
| **RecoFit `Folds 1–4` FRESH (`n=78`)** | Forced `80.8%`, Gated `91.2%` @ `43.6%` cov, Rep MAE `1.63`, `±1` `76.9%` | **Family `76/78 (97.4%)`**, Forced `61/78 (78.2%)`, Gated `81.4%` @ **`89.7%` cov**, **Rep MAE `1.33`**, **`±1 68/78 (87.2%)`**, Joint `53/78` |
| **RecoFit `All-5-Fold` Pooled (`n=94`)** | Forced `81.9%`, Gated `91.9%` @ `39.4%` cov, Rep MAE `1.64`, `±1` `75.5%` | **Family `92/94 (97.9%)`**, Forced `77/94 (81.9%)`, Gated `82.7%` @ **`79.8%` cov**, **Rep MAE `1.22`**, **`±1 81/94 (86.2%)`**, Joint `66/94` |
| **DSADS Cardio (`p7–p8` held-out)** | Forced `31/32 (96.9%)`, Gated `24/24 (100.0%)`, Unk `36/36 (100.0%)` | **Preserved**: Forced `31/32 (96.9%)`, Gated `24/24 (100.0%)`, Unk `36/36 (100.0%)` |
| **STRAP 11 Real Workouts + Night/Day** | `11/11`, lat `91.1s`, Sleep FP `0`, Dec 11 `1`, Dec 12–13 `11` | **Preserved** `11/11` (`start=166.8s`, `end=190.5s`, `lat=91.1s`), Sleep FP `0`, Dec 11 `1`, **Dec 12–13 `9`** |

**Synthetic Benchmark (Separate):** 12-Exercise Perturbed Suite (`36` trials): `36/36 (100.0%)`, Rep MAE `0.83`, within ±1 `36/36 (100.0%)`.

---

## 3. Regression Verification

- `python -m unittest discover -s tests -q`: `Ran 1446 tests in 38.070s — OK (skipped=2, expected failures=6)`, exit `0`.
- `python scripts/check_algorithm_freeze.py --base origin/main`: `Algorithm Regression Guard (schema 2): 16 protected regression tests present.`, exit `0`.
- Swift syntax/symbol parity check (`swift_check.py`): `brace_delta = 0` across all 9 audited Swift files, all 24 symbols present, exit `0`.

---

## 4. Genuine Unresolved Blockers

1. **Unavailable External Datasets**: `uLift` manifest CSV paths returned HTTP `404` on GitHub (`master` & pinned tree SHA), and UCI `REALDISP` archive timed out on network fetch.
2. **Real Accuracy Gaps vs. Research Targets**: Untouched/fresh exact classification (`87.0%` MM-Fit LOSO, `78.2%` RecoFit Folds 1–4, `90.4%` MHEALTH) and Rep MAE (`1.10` MM-Fit bilateral, `1.22` RecoFit pooled) remain below `>=95%` / `<=1.0` targets (`Shoulder Press <-> Chest Press` similarity and alternating bilateral `bicep_curls` where single-wrist IMU counts half of total 2-arm reps). Multi-sport and gym labels stay **shadow-only**.
3. **Native iOS Execution**: `xcodebuild` / `XCTest` could not run on Windows.
