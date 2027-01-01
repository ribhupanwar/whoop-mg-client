# V36–V37 — `WHOOP 5.84.0` New Module Audit, Subject-Disjoint `MM-Fit` Validation of Template-Restricted Auto-Detection & `min_reps = 3` (`2027-01-01`)

> **Scope & Safety:** Clean-room, original implementation inspired by `WHOOP 5.84.0`'s newly documented `AutoDetectionMode.restricted` and `MinimumRepThreshold` (V35 PR `#806`). Zero proprietary weights, SDK code, auth/DRM/payment internals, or personal sensor data exported. Protected physiological algorithms (`docs/ALGORITHM_FREEZE.md`) untouched.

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
