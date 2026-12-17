# STRAP Activity Intelligence — Phase 85–104 Research & Integration Report

**Date:** 2026-12-16
**Branch / PR:** `feat/firmware-motion-decoder-integration-20261216` ([PR #651](https://github.com/ribhupanwar/whoop-mg-client/pull/651))
**Scope:** Independent canonical wrist-mount `56-D` exercise classification, 4-phase `RepEvent` repetition engine, untouched `MHEALTH` + 5-fold `RecoFit` real-dataset validation, Swift/Python parity, bounded buffer lifecycle, and algorithm-freeze compliance.

---

## 1. Key Changes Implemented

1. **Canonical Wrist-Mount Gravity-Aligned `56-D` Embedding & Shadow Multi-Centroid Classifier (`whoop/gym_exercise_intelligence.py`, `ios/Strap/Analysis/GymExerciseIntelligence.swift`)**
   - `embed_canonical_temporal_56d` / `embedCanonicalTemporal56D`: projects 6-DOF IMU into a gravity-aligned horizontal frame `(e_g, e_h1, e_h2)` where `e_h1` aligns with peak horizontal acceleration, then computes per-axis energy ratios, RMS, P90–P10 spreads, multi-lag autocorrelations (`0.3s`, `0.8s`, `1.5s`, `2.5s`), 3-band DFT power spectra (`0.15–0.45 Hz`, `0.45–1.20 Hz`, `1.20–3.00 Hz`) over `|a_dyn|`, `a_par`, `|g|`, and dynamic acceleration CV (`56-D` total).
   - `fit_canonical_multi_centroid` / `fitCanonicalMultiCentroid` & `score_canonical_multi_centroid` / `scoreCanonicalMultiCentroid`: zero-leakage z-normalization + `K=4` L2-normalized multi-centroid cosine similarity + calibrated unknown rejection.
   - `classify_canonical_shadow_56d` / `classifyCanonicalShadow56D`: shadow-only classifier built from clean STRAP biomechanical 12-exercise kinematic specs (no proprietary/WHOOP weights), wired into `ExerciseSetSegment.shadow_canonical_exercise` / `shadowCanonicalExercise`.

2. **Explicit 4-Phase `RepEvent` Architecture & Slow-Rep Adaptation (`whoop/gym_exercise_intelligence.py`, `ios/Strap/Analysis/GymExerciseIntelligence.swift`)**
   - Added `RepEvent(onset_s, peak_s, return_s, completion_s, rom, confidence)` and `detect_rep_events` / `detectRepEvents`.
   - Extended 10 Hz ACF period estimation to `5.5s` (lags `10..55`) with adaptive slow-rep leaky velocity integration (`tau = 0.85s` when `est_period_s > 2.8s`), overlapping candidate suppression (`NMS` at `0.85 * min_gap_s`), incomplete end-of-window turnover guard (`>= 0.15 * eff_prom`), and partial-rep ROM flooring.
   - Added backwards-compatible custom `Decodable` initializers on `ExerciseSetSegment` so older `shadow_gym_set` SQLite rows decode cleanly without missing-key errors.

3. **Bounded Memory Lifecycle & Long-Session Hardening (`ios/Strap/Band/BandLink.swift`, regression tests)**
   - Added `clearRetainedDeepBuffersIfIdle(maxTailFrames: Int = 512)` on deep evidence report completion so raw `retainedDeepFrames` buffers do not accumulate unboundedly in RAM while durable `HistoryDatabase` records remain intact.
   - Added `30,000s` (`>8.3h`) continuous workout stress test and 90° wrist-mount rotation-invariance (`cos > 0.995`) + legacy JSON decode tests.

---

## 2. Benchmark Results (Real vs. Synthetic Strictly Separated)

### Real External Datasets (Evaluated with `whoop.gym_exercise_intelligence` Library Functions)

| Dataset & Split | Protocol | Forced Accuracy | Gated Precision | Coverage | Unknown Rejection | Rep / Notes |
|---|---|---|---|---|---|---|
| **MHEALTH** (`subjects 8–10` **untouched**, `n=188` known + `6` unknown jumps, SHA-1 verified `subjects 2–10`) | `subj 2–5` train, `subj 6–7` calib, `K=4` 56-D canonical cosine | **163/188 (86.7%)** | **146/159 (91.8%)** | **159/188 (84.6%)** | **5/6 (83.3%)** | Top errors: `stairs->walking` (5), `crouch->walking` (5), `crouch->waist_bend` (5), `waist_bend->crouch` (4) |
| **RecoFit Fold-0** (dev/prior-seen, `n=16`) | 5-fold subject-grouped CV (`56-D` canonical + `detect_rep_events`) | **14/16 (87.5%)** | 3/3 (100.0%) | 3/16 (18.8%) | — | Shoulder Press `4/6`; Rep MAE `1.69`, Exact `10/16`, Within ±1 `11/16`, Joint `10/16` |
| **RecoFit Folds 1–4** (**fresh** subjects, `n=78`) | 5-fold subject-grouped CV (`56-D` canonical + `detect_rep_events`) | **63/78 (80.8%)** | **31/34 (91.2%)** | 34/78 (43.6%) | — | Shoulder Press `17/25`; Rep MAE `1.63`, Exact `34/78`, Within ±1 `60/78` (`76.9%`), Joint `49/78` |
| **RecoFit All-5-Fold Pooled** (`n=94`, `43` subjects) | Pooled OOF (`56-D` canonical + `detect_rep_events`) | **77/94 (81.9%)** | **34/37 (91.9%)** | 37/94 (39.4%) | — | Shoulder Press `21/31`; Rep MAE `1.64`, Exact `44/94`, Within ±1 `71/94`, Joint `59/94`; Top errors: `Shoulder<->Chest Press` (`9` + `7`), `Shoulder->LatRaise` (`1`) |
| **DSADS Cardio** (`p7–p8` held-out, `n=32+36`) | `p1–4` train, `p5–6` calib, `32-D` multi-centroid cosine | **31/32 (96.9%)** | **24/24 (100.0%)** | 24/32 (75.0%) | **36/36 (100.0%)** | Gate `(0.75, 0.02)` |

### Synthetic Benchmark (Strictly Labeled Synthetic)

- **12-Exercise Perturbed Synthetic Suite (`36` trials)**: `36/36 (100.0%)` exercise classification, rep MAE `0.83`, within ±1 rep `36/36 (100.0%)`.

---

## 3. Local Verification & Safeguards

- **`python -m unittest discover -s tests -q`**: `Ran 1445 tests in 48.673s — OK (skipped=2, expected failures=6)`, exit `0`.
- **`python scripts/check_algorithm_freeze.py --base origin/main`**: `Algorithm Regression Guard (schema 2): 16 protected regression tests present.`, exit `0`.
- **Swift static brace & symbol parity check (`swift_check.py`)**: `brace_delta = 0` across all 9 audited Swift files, all 20 checked symbols/bindings present, exit `0`.
- **Protected Algorithms Preserved**: No modifications to Sleep V1, Recovery, Strain, HRV, RHR, Respiration, NightTemperature, Calories, PR #650, PR #640, or BLE sync.

---

## 4. Genuine Unresolved Blockers

1. **Unavailable External Datasets**: `uLift` manifest `_segment` raw files return HTTP `404`; UCI `REALDISP` raw archives timed out on external mirror fetches; `MM-Fit` raw sensor archives were not locally present.
2. **RecoFit Press Confusion & Rep Count Target Gap**: Forced RecoFit Pooled classification is `81.9%` (`91.9%` gated precision at `39.4%` coverage) with `Shoulder Press <-> Chest Press` accounting for `16/17` errors, and RecoFit Rep MAE is `1.64` (`75.5%` within ±1) due to unstructured wrist placement differences across barbell rack presses and unlabelled idle transitions. All multi-sport and gym labels remain **shadow-only**.
3. **Native iOS Execution**: `xcodebuild` / `XCTest` cannot run on Windows; Swift parity was verified statically alongside full Python runtime execution.
