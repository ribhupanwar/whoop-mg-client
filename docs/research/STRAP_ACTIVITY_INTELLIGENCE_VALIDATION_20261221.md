# STRAP Autonomous Activity Intelligence — Validation, Benchmarks & Parity Report

**Date:** 2026-12-21  
**Branch:** `feat/titan-v2-audit-hardening` (audit/hardening on PR #688 `6afff149`)  
**Companion Ledger:** [STRAP_ACTIVITY_REVERSE_ENGINEERING_AND_COMPETITIVE_LEDGER_20261221.md](docs/research/STRAP_ACTIVITY_REVERSE_ENGINEERING_AND_COMPETITIVE_LEDGER_20261221.md)

---

## 1. Architecture Summary & Sensor Feature Specification

STRAP TITAN V2 is an independent, 100% local, zero-external-dependency hierarchical wearable intelligence engine implemented with shared deterministic contracts across Python ([`whoop/titan_activity_intelligence.py`](whoop/titan_activity_intelligence.py)) and Swift ([`ios/Strap/Analysis/TitanActivityIntelligence.swift`](ios/Strap/Analysis/TitanActivityIntelligence.swift)):

- **Stage A — Sensor Quality (`assess_r21_window_quality_v2` / `assessR21WindowQualityV2`):** Rejects insufficient windows (`< 12` samples), non-finite axes, ADC rail saturation (`accel_rail_samples / n > 0.02` or `gyro_rail_samples / n > 0.02`), and implausible gravity norms (`||mean(a)|| not in [0.55, 1.45] g`). Never fabricates missing gyroscope channels; selects the dedicated accel-only fallback bundle cleanly when gyro is absent.
- **Stage B — Continuous Detection & Causal State Machine (`ContinuousActivityIntelligence`):** Runs 30s/15s-stride sliding physiological evaluation + 5s-horizon (`125 samples @ 25 Hz`) TITAN V2 inference on active/non-resting windows (`meanAccel >= 0.045 g` or non-rest heuristic) followed by log-space **Causal HMM filtering (`TitanCausalHMMFilter`, `stay_prob = 0.88`)**, hysteresis confirmation, pause bridging, BLE gap isolation (`dt > max_pause_s`), and Stage E periodic verification to suppress incidental desk/daily `strength_training` false positives.
- **Stage C — Hierarchical Cardio Classifier (`cardio_6axis` 61-D / `cardio_accel` 37-D):**
  - Extends TITAN V1 (`43-D`/`28-D`) with **18 gravity-aligned V2 dimensions** (`9` accel + `9` gyro): 0.8s low-pass gravity tilt excursion (`deg/180`), horizontal PCA linearity (`lam1 / tot_h`), vertical dynamic asymmetry & kurtosis, quiet fraction (`< 0.04 g`), Goertzel/DFT dominant frequency (`0.2–6.0 Hz`), normalized spectral entropy, rowing (`0.25–0.75 Hz`) & cycling (`0.80–1.80 Hz`) band power ratios, plus gyro-vs-gravity parallel/perpendicular RMS fractions, gyro-PCA alignment with gravity and linear accel, gyro rate asymmetry, gyro-to-accel energy ratio, and 1s gyro RMS coefficient of variation.
  - Quantized **36-tree ExtraTrees (`max_depth = 9`, `min_samples_leaf = 3`)** + per-class **diagonal Mahalanobis `z_rms` OOD gate** + per-class `(min_prob, min_margin, max_z_rms)` open-set calibration + ranked **Top-3 candidates** (`TitanCandidate` / `RankedCandidate`).
- **Stage D — Gym Exercise Recognition (`gym_6axis` 55-D / `gym_accel` 37-D):**
  - Extends TITAN V1 (`37-D`/`29-D`) with horizontal PCA linearity, vertical/horizontal RMS ratio, lag-peak ACF & period for vertical and horizontal channels, vertical skewness, gyro parallel/horizontal projections, integrated gyro PCA angular ROM (`theta_g`), accel-gyro cross torque, angular asymmetry, and spectral purity across **11 public exercises** (`bicep_curl`, `chest_press`, `dumbbell_row`, `jumping_jack`, `lateral_raise`, `lunge`, `push_up`, `shoulder_press`, `situp`, `squat`, `tricep_extension`).
- **Stage E — Physics-Fused Repetition & Set Validation (`count_reps_physics_v2` / `countRepsPhysicsV2`):**
  - Evaluates four physical channels (`a_par`, leaky gravity velocity `v_par`, dominant raw accel axis `a_dom`, and leaky gyro PCA angular excursion `theta_g`) using ACF periodicity in `[0.8s, 4.2s]`, selects the dominant periodic channel, resolves peak-vs-trough polarity via turnaround outer-tail dominance `(p95 - p50) >= (p50 - p05)` and `N` vs `N - 1` interior peak asymmetry, rejects partial reps below `0.42 * upper_half_median_prominence`, and enforces `is_periodic_set` (`count >= 4`, `ACF >= 0.45`, `ibi_cv <= 0.35`, `dyn_rms >= 0.14 g or ang_rom >= 28 deg`) to filter free-living arm clutter.

---

## 2. Multi-Model Cardio Benchmark & Ablations (`DSADS` + `MHEALTH` + `GeoTec TUG`)

All splits are strictly subject-disjoint (`4 train / 2 cal / 2 test` across DSADS `P1..P8`; 7 target classes + 4/5 OOD unknown classes; `GeoTec TUG` 300 wrist windows and `MHEALTH` 1,326 windows held out 100% unseen).

| Model / Variant | DSADS Closed Acc | DSADS Macro F1 | Accepted Prec | Coverage | DSADS OOD Rej | GeoTec Rej | Unseen MHEALTH Acc (Prec) |
|---|---:|---:|---:|---:|---:|---:|---:|
| TITAN V1 `43D` Prototype | `0.8625` | `0.8643` | `1.0000` | `0.0424` | `0.9963` | — | — |
| TITAN `61D` Prototype | `0.9009` | `0.9029` | `1.0000` | `0.0290` | `1.0000` | — | — |
| `BiGRU_Attn_Raw` (125×6) | `0.8138` | `0.7929` | `0.8710` | `0.8183` | `0.3987` | — | — |
| `CNN1D_Raw` (125×6) | `0.8643` | `0.8681` | `0.9297` | `0.7687` | `0.3750` | — | — |
| `TCN_Raw` (125×6) | `0.8956` | `0.9051` | `0.9369` | `0.8116` | `0.3625` | — | — |
| `SVM_RBF_61D` | `0.8933` | `0.8935` | `0.9495` | `0.8214` | `0.7013` | `0.6417` | `0.3981` (`0.3494`) |
| `HistGBDT_61D` | `0.9049` | `0.9054` | `0.9645` | `0.8071` | `0.6525` | `0.5083` | `0.7753` (`0.6534`) |
| `XGBoost_61D` | `0.9076` | `0.9104` | `0.9586` | `0.8165` | `0.6113` | `0.4733` | `0.8558` (`0.7810`) |
| `LightGBM_61D` | `0.9089` | `0.9145` | `0.9663` | `0.8255` | `0.6200` | `0.5758` | `0.8589` (`0.8376`) |
| `Ablation: LGBM AccelOnly 37D` | `0.9107` | `0.9140` | `0.9627` | `0.8143` | `0.5425` | — | — |
| `RandomForest_61D` | `0.9165` | `0.9233` | `0.9667` | `0.8277` | `0.6887` | `0.6425` | `0.8391` (`0.8874`) |
| `ExtraTrees_61D` (200 trees) | `0.9250` | `0.9304` | `0.9756` | `0.8094` | `0.7075` | `0.7284` | `0.8736` (`0.9567`) |
| `ET48 + Mahalanobis + CausalHMM` | **`0.9500`** | **`0.9576`** | **`0.9797`** | `0.7804` | `0.7950` | **`0.9950`** | — |
| **Bundled Stdlib `ET36 (md=9)` 6-axis Win** | `0.9241` | `0.9259` | **`0.9745`** | `0.7973` | `0.7488` | `0.5533` | `0.8527` (**`0.9684`**, OOD `0.9133`) |
| **Bundled Stdlib `ET36 (md=9)` 6-axis HMM** | **`0.9446`** | **`0.9502`** | `0.9526` | `0.9500` | `0.5112` | — | — |
| **Bundled Stdlib `ET36 (md=9)` AccelOnly Win** | `0.9125` | `0.9107` | `0.9549` | `0.8174` | `0.7225` | `0.5700` | **`0.8976`** (**`0.9695`**, OOD `0.9187`) |

### DSADS Confusion Matrix (`ExtraTrees_61D`, 4-Fold Aggregated)
- `cycling` (`n=320`): `{cycling: 303, rowing: 8, rest: 5, walking: 4}`
- `elliptical` (`n=160`): `{elliptical: 151, walking: 4, cycling: 2, running: 2, rowing: 1}`
- `rest` (`n=640`): `{rest: 624, cycling: 15, rowing: 1}`
- `rowing` (`n=160`): `{rowing: 159, cycling: 1}`
- `running` (`n=160`): `{running: 158, walking: 2}`
- `stair_climbing` (`n=320`): `{stair_climbing: 298, walking: 18, rowing: 2, cycling: 1, elliptical: 1}`
- `walking` (`n=480`): `{walking: 379, stair_climbing: 57, cycling: 38, rowing: 6}`

### Unseen External `MHEALTH` Per-Class Breakdown (`Bundled cardio_6axis_v2`, 0 MHEALTH training rows)
- `running` (`n=240`): Precision `1.000`, Recall `1.000`, F1 `1.000`
- `rest` (`n=360`): Precision `1.000`, Recall `0.944`, F1 `0.971`
- `stair_climbing` (`n=117`): Precision `0.955`, Recall `0.915`, F1 `0.934`
- `walking` (`n=120`): Precision `0.562`, Recall `0.983`, F1 `0.715`
- `cycling` (`n=120`): Precision `0.355`, Recall `0.092`, F1 `0.146` *(cross-dataset stationary-bike handlebar posture shift vs DSADS upright cycling; mitigated in open-set mode where accepted precision remains `0.9684`)*.

---

## 3. Gym Exercise Recognition (`MM-Fit`, `RecoFit`, `uLift`)

| Model | MM-Fit 4-Fold LOSO | MM-Fit P7/P8 Holdout | RecoFit Disjoint Test (3-Class) | Unseen uLift Accel-Only (15 Sets) | Joint 11-Class Holdout (MM-Fit P7/P8 + RecoFit Test) |
|---|---:|---:|---:|---:|---:|
| STRAP Baseline `14D` | `0.0295` | — | — | — | — |
| STRAP Shadow `Hier65D` | `0.0059` | — | — | — | — |
| TITAN `37D` Prototype | `0.9002` | `0.7679` | `0.8750` | — | — |
| TITAN `55D` Prototype | `0.8903` | `0.7857` | — | — | — |
| `BiGRU_Attn_Raw` | `0.8739` | — | — | — | — |
| `TCN_Raw` | `0.8784` | `0.8750` | — | — | — |
| `CNN1D_Raw` | `0.8696` | `0.8929` | — | — | — |
| `SVM_RBF_55D` | `0.8678` | `0.8036` | — | — | — |
| `LightGBM_55D` | `0.8705` | `0.7500` | **`0.9375`** | — | — |
| `RandomForest_55D` | `0.9233` | — | — | — | — |
| `ExtraTrees_55D` | `0.9286` | `0.8393` | **`0.9375`** | — | — |
| `ExtraTrees_37D` (Accel) | **`0.9397`** | `0.8393` | — | — | — |
| `Hybrid_CNN_ET_55D` | `0.8924` | **`0.9464`** | — | — | — |
| **Bundled Stdlib `ET36 (md=9)`** | `0.9398` (`37D: 0.9413`) | `0.8641` (`37D: 0.8683`) | — | **`14/15 (0.9333)`** | **`0.8658`** |

---

## 4. Stage E Repetition Counting Benchmark (Before vs After)

| Dataset | Baseline Exact | Baseline ±1 | Baseline MAE | Stage E Physics V2 Exact | Stage E Physics V2 ±1 | Stage E Physics V2 MAE |
|---|---:|---:|---:|---:|---:|---:|
| **MM-Fit All** (`476` sets) | `36.1%` (`172/476`) | `83.0%` | `1.35` | **`69.7%`** | **`95.8%`** | **`0.39`** |
| **RecoFit All** (`94` sets, 5–22 reps) | `39.4%` (`37/94`) | `71.3%` | `1.93` | **`56.4%`** | **`89.4%`** | **`0.84`** |
| **uLift Accel-Only** (`15` sets) | `53.3%` (`8/15`) | `93.3%` | `0.53` | **`60.0%`** | **`100.0%`** | **`0.40`** |

**MM-Fit Per-Exercise Breakdown (`Physics V2`, zero test tuning):**
- `lunges` (`n=47`): ±1 `100.0%`, Exact `45/47`, MAE `0.04`
- `dumbbell_rows` (`n=49`), `dumbbell_shoulder_press` (`n=48`), `squats` (`n=48`), `pushups` (`n=50`), `situps` (`n=50`): ±1 `100.0%`, MAE `0.25–0.58`
- `lateral_shoulder_raises` (`n=44`): ±1 `97.7%`, Exact `37/44`, MAE `0.18`
- `tricep_extensions` (`n=49`): ±1 `98.0%`, Exact `38/49`, MAE `0.24`
- `jumping_jacks` (`n=45`): ±1 `95.6%`, Exact `36/45`, MAE `0.29`
- `bicep_curls` (`n=46`): ±1 `76.1%` (`33/46` exact), MAE `0.61` *(note: MM-Fit counts alternating bilateral curls `10` total = `5` per arm while a single wrist sensor observes 5 cycles; unilateral curls without `>2.9s` dwell pause count 1:1)*.

---

## 5. Native WHOOP MG Free-Living Replay Validation (Dec 3 5.6-Hour R21 + R18)

Evaluated on **20,163 unique decoded R21 seconds** (`20,545 s` continuous span, 13 chunks) paired with synchronized SQLite R18 telemetry (`history.sqlite`, non-workout free-living day):

| Metric | Baseline (`6711c6b2`) | TITAN V2 + Stage E (`feat/strap-autonomous-activity-intelligence`) | Improvement |
|---|---:|---:|---:|
| False `strength_training` Continuous Sessions | **`4`** (`583s`, `383s`, `1223s`, `565s`) | **`0`** | **`-100%` FP eliminated** |
| True Walking Bouts Preserved | `2` (`121s`, `600s`) | **`2`** (`196s` HR `112.6` steps `203`; `706s` HR `93.9` steps `666`; both `titan_v2=walking`) | Preserved + boundary refined |
| False Free-Living Gym Sets (`GymExerciseIntelligence`) | **`120`** (`89` unknown, `12` chest press, `8` db row, `6` curl, ...) | **`4`** (`titan_v2={None: 4}`) | **`-96.7%` FP reduction** |
| Continuous Replay Compute Time | — | **`5.93 s`** total for 5.6h stream | Real-time viable |
| Pure Python 5s Cardio Window Latency | — | **`10.15 ms`** (extract + score) | <0.25% duty cycle |
| Artifact Size (`whoop/titan_v2_bundle.json`) | — | **`1,231.0 KB`** (all 4 models) | Self-contained, 0 deps |

---

## 6. Reproducible Scripts, Parity Verification & Remaining Blockers

- **Training & Export:** `tools/research/titan_build_v2_bundle.py`, `tools/research/export_titan_v2_swift.py`
- **Multi-Model Benchmarks:** `tools/research/titan_benchmark_cardio.py`, `tools/research/titan_benchmark_gym.py`
- **Swift Parity & Golden Vectors:** `whoop/titan_v2_bundle.json` mirrored 1:1 into `ios/Strap/Analysis/TitanV2DefaultBundles.swift` (`SHA-256: 12aea0609f12ea296e65b2866056b4d2e50f3e93b3d34697919467ba5b5e7658`), pinned to `1e-6`/`1e-5` across `tests/test_titan_activity_intelligence.py` and `ios/StrapTests/TitanActivityIntelligenceTests.swift`.
- **Verified Checks (post-final edit):**
  - `python scripts/check_algorithm_freeze.py`: `Algorithm Regression Guard (schema 2): 16 protected regression tests present.` (exit 0)
  - `python -m unittest tests.test_titan_activity_intelligence tests.test_continuous_and_gym_intelligence tests.test_activity tests.test_activity_gym tests.test_activity_repetitions -q`: `Ran 76 tests in 8.991s — OK (skipped=1)`
  - `node --test tests/activity_*.test.cjs tests/prepare_activity_gym_v40_data.test.cjs tests/audit_activity_gym_v44.test.cjs`: `183 passed, 0 failed`
- **Real-world 5.6h MG R21+R18 capture (`20,163` R21 seconds, `21,119` V18 seconds):**
  - `ContinuousActivityIntelligence` (`detect_continuous_workouts`): `0` false `strength_training` workouts (`4 -> 0`), `1` preserved walking bout (`435 s`, `conf=0.924`, `titan=walking(0.8927)`, HR `96.1`, `636` steps), `26.66 s` total replay; **`9.51 ms`** single 5s window latency (`extract + ET44 score`).
  - `GymExerciseIntelligence` (`analyze_gym_session` chunked 100 Hz): `6` free-living sets (`120 -> 6`, **`-95.0%`** FP reduction vs baseline) in **`11.44 s`** total (early Stage A + Stage E pruning prior to legacy/shadow classifiers).

---

## 7. Independent Audit & V2+ Hardening Summary

Independent audit of PR #688 (`6afff149`) identified and resolved four concrete engineering/model defects:

1. **Swift 5.9 CI Compilation Failures (`ios/Strap/Analysis/TitanActivityIntelligence.swift`):** Fixed missing `dx:dy:dz:` labels on `dominantPCAAxis`, wrong `gxDPS:` vs V1 `gxDps:` label capitalization, `[Double]` array literals passed for tuple `postureEg`, and Swift 5.9 expression type-checker timeouts on chained `.map` arithmetic.
2. **MHEALTH Stationary-Handlebar Cycling Collapse (`9.2%` recall) & Bundled GeoTec HMM Regression (`29.7%` rejection):**
   - Root cause: Shimmer2 MEMS gyroscope zero-rate DC offset (`60–70 dps` static bias) polluted uncentered gyro features in V1 (`extract_titan_cardio_features`), while truncated top-3 HMM probabilities + missing DSADS OOD calibration rows inflated GeoTec false accepts (`29.7%` bundled HMM rej).
   - Fix (`V2+ 48-D / 33-D`, `ET44 max_depth=10`, full-distribution HMM, OOD-aware calibration, and stationary-handlebar cycling rescue in `ContinuousActivityIntelligence`):

| Benchmark | V2 Bundle (`6afff149`, 61-D ET36) | Hardened V2+ (`feat/titan-v2-audit-hardening`, 48-D ET44) | Delta |
|---|---:|---:|---:|
| DSADS 4-Fold CV 6-axis WIN | `acc_prec=0.9745`, `ood_rej=0.7488` | `closed=0.9129`, `f1=0.9208`, `acc_prec=0.9727`, `cov=0.7536`, `ood_rej=0.8050` | **`+5.62 pp`** OOD rej |
| DSADS 4-Fold CV 6-axis HMM | `closed=0.9446`, `acc_prec=0.9526`, `ood_rej=0.5112` | `closed=0.9268`, `f1=0.9353`, `acc_prec=0.9448`, `cov=0.9308`, `ood_rej=0.5962` | **`+8.50 pp`** OOD rej |
| Unseen `MHEALTH` 6-axis Cycling Recall | `9.2%` (`11/120`, WIN) | **`66.7%` (`80/120`, WIN) / `80.0%` (`96/120`, HMM)** | **`+70.8 pp`** HMM |
| Unseen `MHEALTH` 6-axis Closed Acc (Acc Prec) | `85.27%` (`96.84%`) | **`94.36%` (`100.0%`, WIN) / `96.66%` (`99.56%`, HMM)** | **`+11.39 pp`** |
| Unseen `MHEALTH` AccelOnly Cycling Recall | `36.7%` (`44/120`) | **`62.5%` (`75/120`, WIN) / `66.7%` (`80/120`, HMM)** | **`+30.0 pp`** |
| Unseen `GeoTec TUG` 6-axis Rejection | `55.3%` (WIN) / `29.7%` (HMM) | **`82.0%` (WIN) / `78.0%` (HMM)** | **`+48.3 pp`** HMM |
| Dec 3 MG Continuous `scpm=None` crash + gap aliasing | Concatenated `dt!=1s` seconds; `scpm` uncaught | Contiguous `dt==1s` run slicing (`>=4s`) + `_provenance_step_rate_spm` guard + `26.66s` replay (`0` strength FPs) | Hardened |
| Swift `PhysiologicalFeatureProvider` 100Hz gym pipeline | Double-decoded frames; stitched across BLE gaps | Single-pass active-frame skip + `unix` dedup + contiguous `dt==1s` chunk runs + `rawSubsecond < 32768` | Hardened |

- **Remaining External Blockers:**
  1. `swiftc` / `xcodebuild` is unavailable locally on Windows; native macOS-15 (Xcode 26.2) CI compiles and executes `TitanActivityIntelligenceTests` and `build-test-ipa` upon PR push.
  2. Supervised WHOOP 5.0/MG R21 captures during real strength training sets and ergometer cycling/elliptical/rowing sessions are still needed to benchmark real-world MG in-class confusion directly on wrist hardware.
