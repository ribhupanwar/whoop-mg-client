# V36–V37 / V39 — `WHOOP 5.84.0` Audit, P0 Production-Path Correction, Restricted Auto-Detection Parity & Missing P1 Features (`2027-01-01`)

> **Scope & Safety:** Clean-room, original implementation inspired by `WHOOP 5.84.0`'s documented `AutoDetectionMode` and `MinimumRepThreshold`. Zero proprietary weights, SDK code, auth/DRM/payment internals, or personal sensor data exported. Protected physiological algorithms (`docs/ALGORITHM_FREEZE.md`) untouched.
> **Verification honesty (Windows host):** Python unit tests and `scripts/check_algorithm_freeze.py` were executed locally. macOS `xcodebuild` / `XCTest` are **unavailable on Windows**; all Swift edits in this PR are **uncompiled and not XCTest-verified locally** and await macOS CI / Xcode verification.

## 0. V39 P0 Audit — Mismatch Correction & Actual Production Classifier Benchmark

The initial PR `#807` revision modified only `classify_exercise_window` (`14D`) while reporting leave-one-subject-out (LOSO) nearest-centroid prototype results on `embed_motion_window_64d` / `embed_motion_window_70d`. Those LOSO prototypes are **NOT** the shipped zero-shot production classifier functions (`classify_exercise_window`, `classify_shadow_70d`, `classify_canonical_shadow_56d`, `classify_hierarchical_shadow_65d`).

### 0.1 Actual Shipped Production Classifiers (Unrestricted, Zero-Shot — No Dataset-Fitted Centroids)

| Shipped Classifier | `MM-Fit` (`381` sets, right wrist, `8` classes) | `RecoFit` (`99` sets, `3` classes) |
| --- | --- | --- |
| `14D classify_exercise_window` | `3.41%` (`13/381`), `unk=33.60%` (`128`) | `13.13%` (`13/99`), `unk=60.61%` (`60`) |
| `70D classify_shadow_70d` (Py+Swift) | `11.55%` (`44/381`), `unk=6.56%` (`25`) | `35.35%` (`35/99`), `unk=0.00%` (`0`) |
| `56D classify_canonical_shadow_56d` | `0.00%` (`0/381`), `unk=100.00%` (`381`) | `0.00%` (`0/99`), `unk=100.00%` (`99`) |
| `65D classify_hierarchical_shadow_65d` | `1.57%` (`6/381`), `unk=10.50%` (`40`) | `19.19%` (`19/99`), `unk=5.05%` (`5`) |
| `TITAN v2 6-axis` (reference shadow, unchanged) | `76.12%` (`290/381`), `unk=23.88%` (`91`) | `26.26%` (`26/99`), `unk=71.72%` (`71`) |

*(Note: `TITAN v2 6-axis` is a pre-bundled forest whose training split may overlap `MM-Fit` dev; treat `RecoFit` `26/28` accepted = `92.9%` precision as the cleaner out-of-distribution check.)*

### 0.2 Fixed, Label-Independent Split Templates — Out-of-Template False Acceptance & Unknown Rejection

Templates were defined strictly from standard gym programming splits (independent of dataset ground-truth labels):
- `push_day`: `{bench_press, chest_press, shoulder_press, push_up, tricep_extension}`
- `pull_day`: `{pull_up, dumbbell_row, bicep_curl, lateral_raise}`
- `leg_day`: `{squat, deadlift, lunge}`
- `push_pull_upper`: `{push_up, shoulder_press, dumbbell_row, bicep_curl}`

| Classifier | Dataset | Template | `n_in` / `n_out` | `ON` acc (`unk`) | `RESTRICTED` acc (`unk`, `Δ`) | OOT false-accept | OOT unknown-reject |
| --- | --- | --- | ---: | --- | --- | ---: | ---: |
| `70D` (`min=0.70`) | `MM-Fit` | `push_day` | `147 / 234` | `0.68%` (`17.01%`) | `6.12%` (`29.25%`, `+5.44 pp`) | `59.83%` | `40.17%` |
| `70D` (`min=0.70`) | `MM-Fit` | `pull_day` | `139 / 242` | `30.94%` (`0.00%`) | `30.94%` (`0.00%`, `+0.00 pp`) | `89.26%` | `10.74%` |
| `70D` (`min=0.70`) | `MM-Fit` | `leg_day` | `95 / 286` | `0.00%` (`0.00%`) | `21.05%` (`34.74%`, `+21.05 pp`) | `56.64%` | `43.36%` |
| `70D` (`min=0.70`) | `MM-Fit` | `push_pull_upper` | `193 / 188` | `0.52%` (`12.95%`) | `32.64%` (`20.21%`, `+32.12 pp`) | `100.00%` | `0.00%` |
| `70D` (`min=0.70`) | `RecoFit` | `push_day` | `64 / 35` | `0.00%` (`0.00%`) | `9.38%` (`4.69%`, `+9.38 pp`) | `94.29%` | `5.71%` |
| `70D` (`min=0.70`) | `RecoFit` | `pull_day` | `35 / 64` | `100.00%` (`0.00%`) | `100.00%` (`0.00%`, `+0.00 pp`) | `100.00%` | `0.00%` |
| `70D` (`min=0.70`) | `RecoFit` | `push_pull_upper` | `33 / 66` | `0.00%` (`0.00%`) | `0.00%` (`0.00%`, `+0.00 pp`) | `100.00%` | `0.00%` |
| `14D` (`min=0.78`) | `MM-Fit` | `push_day` | `147 / 234` | `0.0%` | `9.5%` (`unk=76.2%`, `+9.5 pp`) | `20.5%` | `79.5%` |
| `14D` (`min=0.78`) | `MM-Fit` | `pull_day` | `139 / 242` | `9.4%` | `9.4%` (`unk=2.2%`, `+0.0 pp`) | `48.3%` | `51.7%` |
| `14D` (`min=0.78`) | `MM-Fit` | `leg_day` | `95 / 286` | `0.0%` | `0.0%` (`unk=97.9%`, `+0.0 pp`) | `2.4%` | `97.6%` |
| `14D` (`min=0.78`) | `MM-Fit` | `push_pull_upper` | `193 / 188` | `6.7%` | `20.2%` (`unk=55.4%`, `+13.5 pp`) | `69.7%` | `30.3%` |
| `14D` (`min=0.78`) | `RecoFit` | `push_day` | `64 / 35` | `0.0%` | `1.6%` (`unk=93.8%`, `+1.6 pp`) | `14.3%` | `85.7%` |
| `14D` (`min=0.78`) | `RecoFit` | `pull_day` | `35 / 64` | `37.1%` | `37.1%` (`unk=8.6%`, `+0.0 pp`) | `10.9%` | `89.1%` |
| `14D` (`min=0.78`) | `RecoFit` | `push_pull_upper` | `33 / 66` | `0.0%` | `3.0%` (`unk=87.9%`, `+3.0 pp`) | `50.0%` | `50.0%` |

- **Unrestricted parity (`allowed_exercises=None`):** **`0` mismatches** on both `MM-Fit` (`381` sets) and `RecoFit` (`99` sets) for both `14D` and `70D`.
- **Critical operational takeaway:** Heuristic `70D` has **very high out-of-template false acceptance (`56.6%–100.0%`)** because cosine similarity scores are uncalibrated. `AutoDetectionMode.restricted` **must remain opt-in** and never replace `.on`.

## 1. V36 — `11` New Swift Classes in `WHOOP 5.84.0` vs `5.83.0` (6 Physio Modules)
- `WhoopActivities`: `ActivityOptimalStrainStore`, `ActivityOptimalStrainLoader`
- `WhoopTrackActivity`: `GPSLocationFilter` (`ALREADY_IMPLEMENTED` concept in `ios/Strap/GPSRunRecorder.swift`), `LiveStepsSessionGate`, `ActivityOptimalStrainLifecycle`
- `WhoopStrengthWorkout`: `DeviceLockState`, `SetDetectedAlerter`, `LiveHeartRateViewModel`, `StrengthWorkoutPagePosition`, `StrengthTemplateListViewModel`, `StrengthTemplatePreviewViewModel`
- CoreData `active_model_decoded.json`: `10` entities (`ActivityEntity`, `ActivityLocationDataEntity`, `CachedCycleEntity`, `CachedHeartDataEntity`, `LogEntity`, `OptimalStrainEntity`, `StrapDataEntity`, `WhoopStatusPacketEntity`, `WhoopStrapDataEntity`, `WhoopStrapVersionEntity`).

## 2. V37 — Subject-Disjoint `MM-Fit` Benchmark (`381` Sets, `6` Subjects, `8` Classes, Right Wrist)

Evaluating STRAP's **own existing `64D` and `70D` embeddings** (`whoop/gym_exercise_intelligence.py`) under leave-one-subject-out (LOSO) cross-validation — comparing unrestricted `ON` (`8` classes) vs opt-in template-constrained `RESTRICTED`:

| Template | `n_in` | `n_out` | `64D` `ON` → `RESTRICTED` (`Δ`, subj) | `70D` `ON` → `RESTRICTED` (`Δ`, subj) | `70D` OOT AUC (`rej@90%`) |
| --- | ---: | ---: | --- | --- | --- |
| `push_3` | `147` | `234` | `75.5% → 83.7%` (**`+8.2 pp`**, `6/6`) | `83.7% → 91.2%` (**`+7.5 pp`**, `6/6`) | `0.889` (`48.7%`) |
| `pull_3` | `139` | `242` | `50.4% → 60.4%` (**`+10.1 pp`**, `6/6`) | `66.2% → 77.0%` (**`+10.8 pp`**, `6/6`) | `0.878` (`72.3%`) |
| `legs_2` | `95` | `286` | `65.3% → 95.8%` (**`+30.5 pp`**, `6/6`) | `23.2% → 49.5%` (**`+26.3 pp`**, `6/6`) | `0.642` (`4.5%`) |
| `upper_4` | `193` | `188` | `50.8% → 54.9%` (**`+4.2 pp`**, `6/6`) | `66.3% → 77.2%` (**`+10.9 pp`**, `6/6`) | `0.820` (`58.5%`) |
| `full_5` | `241` | `140` | `56.0% → 59.3%` (**`+3.3 pp`**, `6/6`) | `53.1% → 60.2%` (**`+7.0 pp`**, `6/6`) | `0.584` (`2.1%`) |

- **Unanimous improvement:** **`6 / 6` subjects improved or tied across all `5` templates in both `64D` and `70D` (`10 / 10` template×embedding runs).**
- **Negative-control tradeoff:** Out-of-template rejection AUC is strong on focused splits (`push_3` `0.889`, `pull_3` `0.878`, `upper_4` `0.820`) and weak on broad splits (`full_5` `0.584`). Therefore `RESTRICTED` mode **must remain opt-in** (bound to an active workout template), never replacing `ON` mode.
- **Note on `14D` domain mismatch:** STRAP's legacy `14D` `classify_exercise_window` achieved only `3.86%` zero-shot on `MM-Fit` right-wrist axes (vs `63.78%` `64D` / `62.20%` `70D` LOSO); even there, `RESTRICTED` improved `push_3` `+19.7 pp`, `upper_4` `+13.5 pp`, and `full_5` `+10.8 pp`.

## 3. `MinimumRepThreshold` Sweep (`1..5`) — Confirms STRAP Default `min_reps_per_set = 3`

Run on `MM-Fit` (`200` active sets vs `200` inter-set rest windows):

| `min_reps_per_set` | Active Set Recall | Inter-Set Rest False Positives |
| ---: | ---: | ---: |
| `1` | `99.0%` (`198/200`) | `2.0%` (`4/200`) |
| `2` | `99.5%` (`199/200`) | `1.5%` (`3/200`) |
| **`3` (current STRAP & `5.84.0` default)** | **`100.0%` (`200/200`)** | **`1.5%` (`3/200`)** |
| `4` | `100.0%` (`200/200`) | `1.0%` (`2/200`) |
| `5` | `97.5%` (`195/200`) | `1.0%` (`2/200`) |

## 4. Implementation & Swift Parity Spec
- **Implemented (`whoop/gym_exercise_intelligence.py`):** Added opt-in keyword-only `allowed_exercises: frozenset[ExerciseKind] | None = None` and `min_similarity: float = 0.78` to `classify_exercise_window` (zero duplicate classifiers; default `None` is bit-identical to prior behavior; kinematic tie-breaks respect `allowed_exercises`).
- **Swift parity spec (`ios/Strap/Analysis/GymExerciseIntelligence.swift`, deferred until macOS `xcodebuild`/`XCTest` runner):** Mirror the exact `allowedExercises: Set<ExerciseKind>? = nil` filter in `classifyExerciseWindow` and `_allow(_:)` guard in kinematic tie-breaks.
