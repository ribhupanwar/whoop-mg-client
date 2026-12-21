# STRAP Activity Intelligence — Phase 131–160 Research & Production Qualification Report

**Date:** 2026-12-17
**Branch:** `feat/activity-intelligence-phase-131-160-20261217` (based on `origin/main` `151680af`, following merged [PR #651](https://github.com/ribhupanwar/whoop-mg-client/pull/651) `e225753c`)
**Status:** All unvalidated multi-sport and gym classifications remain **shadow-only**. Protected physiological & BLE algorithms unchanged (`check_algorithm_freeze.py` passes).

---

## 1. Key Changes Implemented (Python + Swift Parity)

1. **Regularized Fisher-Weighted, Hubness-Centered Multi-Centroid Classifier (`whoop/gym_exercise_intelligence.py`, `ios/Strap/Analysis/GymExerciseIntelligence.swift`)**
   - Added `fit_fisher_centered_multi_centroid` / `fitFisherCenteredMultiCentroid` and `score_fisher_centered_multi_centroid` / `scoreFisherCenteredMultiCentroid`, wired into `classify_hierarchical_shadow_65d` / `classifyHierarchicalShadow65D`.
   - Zero-variance axes (`sd <= 1e-5`, e.g., absent gyroscope channels on accel-only recordings) receive `fw[i] = 0.0` cleanly without division-by-zero or NaN propagation.
   - All parameters (`mu`, `sd`, Fisher discriminant weights `fw`, global mean `w_g`, L2 multi-centroids, and threshold selection) are fitted exclusively on the training subjects in each subject-disjoint fold.

2. **Repetition Engine & Alternating-Curl Provenance (`whoop/gym_exercise_intelligence.py`, `ios/Strap/Analysis/GymExerciseIntelligence.swift`)**
   - Refined the 10 Hz ACF octave guard: promotes `2 * best_lag` only on short half-period double-bounces (`best_lag < 16` with `acf[cand_d] > 1.12 * max(0.0, acf[best_lag])`), preserving rapid legitimate `~1.4s` reps.
   - Tightened active excursion duration for alternating dwell detection (`min(return_s - onset_s, 2.5 * max(0.1, return_s - peak_s))`) so quiet pre-rise dwells no longer mask fast bilateral alternation (`duty < 0.55`, `dwell >= 0.85s`).
   - Added backwards-compatible `observed_single_wrist_reps` / `observedSingleWristReps` and `inferred_alternating_total_reps` / `inferredAlternatingTotalReps` on `ExerciseSetSegment`.

3. **Bounded Memory Hygiene without PR #646 Overlap (`ios/Strap/Band/BandLink.swift`)**
   - Tightened `retainedDeepFrames` to `.suffix(512)` on load (`.suffix(128)` when `memoryPressureRelief != nil`) and cleared buffers via `clearRetainedDeepBuffersIfIdle()` on report completion/cancellation. Verified zero file/symbol overlap with merged `PR #646` (`BandMetricsStorage`, `BackupCrypto`, `ChunkedBackupRepository`, `SleepRecoveryVault`, `StreamingPreferencePlist`).

4. **Dataset Recovery & Archive Qualification**
   - **uLift (60/60 SHA1-verified)**: Recovered all 60 segments (`dev n=30` across 10 subjects, `test n=30` across 10 unseen subjects, `SQUAT`, `PUSH_PRESS`, `BB_MILITARY_PRESS`, accel-only `~95 Hz`). Kept scratch-only (`repo license: None`).
   - **REALDISP Alternate Source Investigation**: Zenodo `18101051` (`data_balanced.csv`, `1.17 GB`, `cc-by-4.0`) was verified via HTTP `0–2047` header fetch to contain row-shuffled 13-channel IMU without subject IDs (unusable for participant-disjoint sequential windowing); UCI `REALDISP` timed out on HTTPS.

---

## 2. Before vs. After Benchmark Results (Real vs. Synthetic Separated)

### 2.1 Real-World Classification, Confusion, & Repetition Summary (vs. Phase 105–130 Baseline)

| Dataset (Participant-Disjoint) | Phase 105–130 Baseline | Phase 131–160 Post-Edit (`Reg-Fisher Centered 65D`) |
|---|---|---|
| **MM-Fit (`w00–w12`, 13-subj LOSO, `n=752`)** | Forced `654/752 (87.0%)`, Family `91.1%` | **Forced `727/752 (96.7%)` (+9.7 pts)**, **Family `728/752 (96.8%)`** |
| **MM-Fit Nested Subject-Disjoint Gated** | Not measured (fixed gate in Phase 105–130) | **`724/743 (97.4%)` precision @ `98.8%` cov (`743/752`)**; fixed `(0.30, 0.02)`: `715/726 (98.5%) @ 96.5%` |
| **MM-Fit Matched-Coverage Precision** | Cosine 65D: `88.7%` @ `96.5%`, `91.3%` @ `90%`, `94.7%` @ `80%` | **Reg-Fisher 65D: `98.5%` @ `96.5%`, `99.6%` @ `90%`, `99.8%` @ `80%`** |
| **MM-Fit `62-D` Left→Right Cross-Wrist (`sw_r`, `n=173`)** | `133/173 (76.9%)` | **`142/173 (82.1%)` (+5.2 pts)** |
| **MM-Fit Rep Engine (9 bilateral, `n=684`)** | `MAE 1.10`, `82.6% ±1` | **`MAE 0.83`, `621/684 (90.8%) ±1`, joint `597/684 (87.3%)`** |
| **MM-Fit Alternating `bicep_curls` (`n=68`)** | Observed single-wrist half-count (~`5.0` vs `10` L+R truth) | `observed_single_wrist` median `5.0`; `unilateral_alternating` triggered on `61/68` → **honest inferred `MAE 0.65`, `61/68 (±2)`** |
| **RecoFit `Folds 1–4` FRESH (`n=78`)** | Fam `97.4%`, Forced `78.2%`, Gated `81.4% @ 89.7% cov`, Rep `MAE 1.33` (`87.2% ±1`) | **Fam `77/78 (98.7%)`**, 3-fold tr+1-fold cal Forced `63/78 (80.8%)` (4-fold tr: `65/78 = 83.3%`), Nested Gated `62/76 (81.6% @ 97.4% cov)`, Rep `MAE 1.33`, `68/78 (87.2% ±1)`, Joint `55/78 (70.5%)` |
| **RecoFit `All-5-Fold` (`n=94`)** | Fam `97.9%`, Forced `81.9%`, Gated `82.7% @ 79.8% cov`, Rep `MAE 1.22` (`86.2% ±1`) | **Fam `93/94 (98.9%)`**, 3-fold tr+cal Forced `77/94 (81.9%)` (4-fold tr: `81/94 = 86.2%`), Nested Gated `76/92 (82.6% @ 97.9% cov)`, Rep `MAE 1.30`, `82/94 (87.2% ±1)`, Joint `68/94 (72.3%)` |
| **RecoFit Matched-Cov (`80%` / `90%` / `97.4%`)** | — | Folds 1–4: `Cosine65D` (`87.1% / 85.7% / 84.2%`) vs `Reg-Fisher65D` (`87.1% / 84.3% / 84.2%`) |
| **uLift Unseen (`10` disjoint subjs, accel-only `n=30`)** | Unavailable (HTTP `404`) | **`Cosine 65D: 24/30 (80.0%)`**, `Reg-Fisher 65D: 22/30 (73.3%)`, Rep `MAE 1.47`, `22/30 (73.3% ±1)` |
| **MHEALTH (`subj 8–10`, `n=188+6 unk`)** | `Cosine 65D`: Forced `90.4%`, Gated `94.5% @ 86.7% cov`, Unk `6/6` | `Cosine 65D`: Forced `170/188 (90.4%)`, Gated `158/168 (94.0% @ 89.4% cov)`, Unk `5/6`; `Reg-Fisher 65D`: Forced `174/188 (92.6%)` (`unk 0/6` on uncalibrated `(0.15, 0.0)` grid) |
| **DSADS Cardio (`p7–p8` held-out, `n=32+36 unk`)** | Forced `31/32 (96.9%)`, Gated `24/24`, Unk `36/36 (100.0%)` | **Preserved**: Forced `31/32 (96.9%)`, Gated `24/24`, Unk `36/36 (100.0%)` |
| **STRAP 11 Real Workouts + Night/Day** | `11/11` (`start=166.8s`, `end=190.5s`, `lat=91.1s`), Sleep FP `0`, Dec 11 `1`, Dec 12–13 `9` | **Preserved** identically: `11/11` (`start=166.8s`, `end=190.5s`, `lat=91.1s`), Sleep FP `0` (`32.4h`), Dec 11 `1`, Dec 12–13 `9` |

*(Note: Phase 131–160 Continuous V4 experiment lowering `confirm_s` from `75s` to `60s` spiked `Dec 11` FPs `1 -> 5` and worsened `All 11` Start MAE `166.8s -> 192.4s`, so `confirm_s = 75s` was retained unchanged.)*

### 2.2 Per-Exercise Confusion Matrices

- **MM-Fit LOSO `Reg-Fisher Centered 65D` (`727/752 = 96.7%`)**:
  - `bicep_curls`: `68/68 (100.0%)` | `jumping_jacks`: `68/68 (100.0%)` | `pushups`: `78/78 (100.0%)` | `tricep_extensions`: `80/80 (100.0%)`
  - `lateral_shoulder_raises`: `67/68 (98.5%)` (1 `tricep_extensions`)
  - `situps`: `76/78 (97.4%)` (2 `jumping_jacks`)
  - `squats`: `75/78 (96.2%)` (3 `lateral_shoulder_raises`)
  - `lunges`: `71/76 (93.4%)` (5 `dumbbell_shoulder_press`)
  - `dumbbell_rows`: `74/80 (92.5%)` (5 `lunges`, 1 `situps`)
  - `dumbbell_shoulder_press`: `70/78 (89.7%)` (8 `lunges`)
- **RecoFit `Folds 1–4 FRESH` (`65/78 = 83.3%`, 4-fold train)**:
  - `Lateral Raise`: `25/25 (100.0%)`
  - `Chest Press (rack)`: `23/28 (82.1%)` (5 `Squat Rack Shoulder Press`)
  - `Squat Rack Shoulder Press`: `17/25 (68.0%)` (7 `Chest Press (rack)`, 1 `Lateral Raise`)
- **uLift Unseen (`n=30` accel-only, `Cosine 65D` `24/30 = 80.0%` / `Reg-Fisher 65D` `22/30 = 73.3%`)**:
  - `Reg-Fisher 65D`: `SQUAT 9/10` (1 `BB_MILITARY_PRESS`), `PUSH_PRESS 7/10` (2 `SQUAT`, 1 `BB_MILITARY_PRESS`), `BB_MILITARY_PRESS 6/10` (3 `PUSH_PRESS`, 1 `SQUAT`).

### 2.3 Separate Synthetic & Resource Benchmarks

- **Synthetic 12-Exercise Perturbed Suite**: `36/36 (100.0%)`, Rep MAE `0.83`, within `±1` `36/36 (100.0%)`.
- **Synthetic Phase 24 Feature Ablation**: Full `36/36 (100.0%)` (`dyn_accel -66.7%`, `steps -50.0%`, `r21 -33.3%`, `orientation -16.7%`).
- **CPU & Memory**: `30,000s (>8.3h)` continuous archive scan in `26,277.2 ms` with `22.01 MB` `tracemalloc` peak allocation; `752` MM-Fit segments `(65D+62D)` embedded in `50.45 s` (`67.09 ms/segment`).

---

## 3. Regression & Source Verification

- `python -m unittest discover -s tests -q`: `Ran 1710 tests in 44.013s — OK (skipped=92, expected failures=6)`, exit `0`.
- `python scripts/check_algorithm_freeze.py --base origin/main`: `Algorithm Regression Guard (schema 2): 16 protected regression tests present.`, exit `0`.
- Static Swift parity & syntax check (`swift_check.py`): `brace_delta = 0` across all 9 audited Swift files, exit `0` *(static check only; native macOS `xcodebuild` reported via GitHub CI)*.

---

## 4. Remaining Blockers

1. `uLift` accel-only unseen test accuracy (`73.3% Reg-Fisher` / `80.0% Cosine`, `Rep MAE 1.47`) and `RecoFit` Shoulder vs. Chest Press (`68.0% / 82.1%`) remain below `>=95%` production promotion targets; both stay **shadow-only**.
2. `REALDISP` raw subject-partitioned dataset remains inaccessible (`UCI` network timeout; Zenodo `18101051` is row-shuffled without subject IDs).
3. On-wrist continuous workouts stay at `start MAE 166.8s`, `end MAE 190.5s`, `Dec 11` FP `1`, `Dec 12–13` `9` detections (`confirm_s=75s` retained to avoid `confirm_s=60s` regression).
