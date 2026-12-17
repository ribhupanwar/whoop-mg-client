# STRAP Phases 71–84: 70D Gravity-Aligned Classifier, Class-Conditioned 4-Phase Repetition Engine & >8h Streaming Audit (2026-12-16)

## 1. Real-World Classifier & Repetition Qualification (Fresh Folds 1–4 vs. Prior-Seen Fold-0)

Evaluated strictly participant-separated across all `43` human subjects (`94` clean sets, `232,046` 50 Hz IMU samples, SHA-verified stream `recordings.csv` `bc7179...` & `samples.csv` `68ef6b...`), separating **Fold-0 (previously inspected)** from **Folds 1–4 (fresh unseen folds)**:

| `RecoFit` 5-Fold Subject-Grouped CV | `f64` (Prior 64D) | **`f70` (`64D + 6` Gravity-Aligned Physics)** |
|---|---|---|
| **Fold-0 (prior-seen, `n=16`)** | Forced `12/16 (75.0%)`, Gated `11/14 (78.6%, cov 14/16)`, Shoulder `2/6` | Forced `12/16 (75.0%)`, Gated `11/14 (78.6%, cov 14/16)`, Shoulder `2/6` |
| **Folds 1–4 (FRESH unseen, `n=78`)** | Forced `63/78 (80.8%)`, Gated `41/43 (95.3%, cov 43/78)`, Shoulder `17/25` | **Forced `64/78 (82.1%)`**, Gated `39/41 (95.1%, cov 41/78)`, Shoulder `17/25` |
| **All-5-Fold Pooled OOF (`n=94`)** | Forced `75/94 (79.8%)`, Gated `52/57 (91.2%, cov 57/94)` | **Forced `76/94 (80.9%)`**, Gated `50/55 (90.9%, cov 55/94)` |

- **Class-Conditioned Causal 4-Phase Repetition Engine** (`count_reps_causal(..., exercise_hint=...)` & `analyze_gym_session` / `analyzeSession`):
  - Separates rotational lifts (`LATERAL_RAISE`, `BICEP_CURL`, `TRICEP_EXTENSION`, `DUMBBELL_ROW` -> gravity-arc excursion, `min_period = 0.85s`) from linear compound lifts (`SHOULDER_PRESS`, `CHEST_PRESS`, `BENCH_PRESS`, `PUSH_UP`, `SQUAT`, `DEADLIFT`, `PULL_UP`, `LUNGE` -> gravity-projected/dominant-axis leaky velocity `tau = 0.65s` + octave-guarded `10 Hz` ACF + single consistent axis inside pre-segmented sets):

| `RecoFit` Rep Counter Benchmark | Baseline Causal EMA/Velocity | **Class-Conditioned 4-Phase Causal** |
|---|---|---|
| **Fold-0 (prior-seen, `n=16`)** | `MAE = 1.44`, `exact = 8/16 (50.0%)`, `±1 = 13/16 (81.2%)` | `MAE = 2.06`, **`exact = 11/16 (68.8%)`**, `±1 = 13/16 (81.2%)` |
| **Folds 1–4 (FRESH unseen, `n=78`)** | `MAE = 1.92`, `exact = 27/78 (34.6%)`, `±1 = 52/78 (66.7%)` | **`MAE = 1.42`** (**`-26.0%`**), **`exact = 39/78 (50.0%)`**, **`±1 = 65/78 (83.3%)`** |
| **All-5-Fold Pooled OOF (`n=94`)** | `MAE = 1.84`, `exact = 35/94 (37.2%)`, `±1 = 65/94 (69.1%)` | **`MAE = 1.53`**, **`exact = 50/94 (53.2%)`**, **`±1 = 78/94 (83.0%)`** |

- **Real External `DSADS` (`188` right-arm `25 Hz` `5s` segments; `p1–p4` train `64`, `p5–p6` calib `56`, `p7–p8` held-out `68`)**: `32D` multi-centroid cosine achieved **`31/32 (96.9%)` forced**, **`24/24 (100.0%)` gated (`cov 24/32`)**, **`36/36 (100.0%)` unknown rejected** (`gate=(0.75, 0.02)`).
- **Separate Synthetic 12-Exercise Perturbed Suite (`36` trials)**: **`36/36 (100.0%)`**, **`rep MAE = 0.67`**, **`within ±1 = 36/36 (100.0%)`**.

## 2. Production Shadow Wiring & >8h Memory-Bounded Streaming

- Connected `embed_motion_window_70d` / `embedMotionWindow70D` + `classify_shadow_70d` / `classifyShadow70D` directly inside `GymExerciseIntelligence.analyze_gym_session` / `analyzeSession` (`ExerciseSetSegment.shadow70DExercise`, `shadow70DConfidence`, kept shadow-only).
- Removed the `28,800`-frame (`8h`) silent cap in [PhysiologicalFeatureProvider.swift](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/firmware-utilization-integration/ios/Strap/Analysis/PhysiologicalFeatureProvider.swift) (`evaluateContinuousActivityAndGym`): streams `0..<deepFrames.count` in `300`-frame overlapping (`stride = 240`) `autoreleasepool` passes without `Array` slice copies, keeping peak transient working buffers at `O(300)` (`~1.5 MB/chunk`) + `O(sets)` summary output + caller `O(frames)` byte-slice refs.
- **Unresolved / Blockers**: On Fold-0, `4` of `6` Shoulder Press sets still misclassified to Chest Press (`MAE = 2.06` vs `1.44`, though exact count rose `8/16 -> 11/16`); Fold-1–4 fresh target gap vs aspirational `MAE <= 1.0` / `within ±1 >= 90%` remains `0.42` MAE / `6.7%`; native `xcodebuild` / `XCTest` requires macOS CI; raw `MM-Fit`, `MHEALTH`, `REALDISP`, and `uLift` waveforms were absent or timed out locally (`MHEALTH` subject mirror log read timed out at TLS `25s`, zero partial data retained).
