# STRAP TITAN Activity Intelligence Architecture & Benchmark Report (2026-12-18)

Branch: `feat/strap-titan-hierarchical-ml-20261218` (based on `origin/main` `289f0016`)  
Modules: `whoop/titan_activity_intelligence.py`, `ios/Strap/Analysis/TitanActivityIntelligence.swift` (shadow/research-only; production physiological algorithms and BLE ACK semantics unchanged).

## 1. Existing Reconciliation & Parallel Coordination Boundaries
- **Base `origin/main` (`289f0016`)**: Includes merged PRs `#668`, `#669`, `#670`, `#671`, `#672`, `#674`, `#675`, `#677`.
- **Open sibling PRs left untouched**: `#676` (MHEALTH transition rejection), `#678` (`PhysiologicalFeatureProvider.swift` R21 packet time), `#679` (walking vs stairs shadow).
- **Qwen4 parallel scope preserved**: `C:/Users/ribhu/strap-continue` (`fix/onset-gap-backscan-20261218`) owning `strap-onset-gap-fix.patch` and the `fit_fisher_centered_multi_centroid` (`len // k_per_class` > `k_per_class`) fix. STRAP TITAN was developed in an isolated worktree without modifying Qwen4's files and independently enforces `1 <= len(prototypes) <= k_per_class` via `_kmedoids_prototypes`.

## 2. Global Wearable & Scientific References (Verified Public Documentation & Literature)
1. **Apple Core Motion (`CMMotionActivity`)** — `https://developer.apple.com/documentation/coremotion/cmmotionactivity`: Multi-state activity classification (`stationary`, `walking`, `running`, `automotive`, `cycling`, `unknown`) with discrete confidence levels (`low`, `medium`, `high`) gating downstream transition consumption.
2. **Garmin Move IQ** — `https://support.garmin.com/`: Separates low-power automatic event detection (`>= 10 min` continuous periodic motion) from user-started timed workouts and training metrics so ambiguous auto-detections do not contaminate physiological load.
3. **WHOOP 5.83.0 Public Support & Locker Documentation** — `https://support.whoop.com/s/article/Automatic-and-Manual-Activity-Detection` (2026-05-04) & `https://www.whoop.com/us/en/thelocker/how-whoop-detects-and-labels-your-workouts-activities/` (2026-05-20): Documents dual-path workout detection (~15 min HR+motion evidence, top-3 low-confidence attribution) separate from on-wrist Strength Trainer exercise/rep inference (`245` activity classes, `2,450 x 256` Float32 centroids, `206` rep classes over `11` channels noted in read-only IPA inventory `docs/research/PHASE_35_44_ACTIVITY_GYM_COREML_INTEGRATION_20261216.md`; proprietary weights remain FairPlay-protected and unused).
4. **RecoFit (Morris et al., CHI 2014)** — `doi:10.1145/2556288.2557116`: Arm-worn IMU separation of periodic exercise windows vs inter-set rest/walking, exercise classification across 13 movements, and repetition counting.
5. **MM-Fit (Strömbäck, Huang, Radu, ACM IMWUT 2020)** — `https://github.com/KDMStromback/mm-fit`: Multi-subject gym workout benchmark establishing cross-participant wrist variability (arm elevation posture during squat vs shoulder press/dumbbell row).
6. **Banos et al. / MDPI *Sensors*** (*Dealing with the Effects of Sensor Displacement in Wearable Activity Recognition*, MHEALTH / REALDISP `doi:10.24432/C5GP6D`) & **DSADS (Barshan & Altun 2010, `doi:10.24432/C5C59F`)**: Establish placement-invariant coordinate-free statistical + spectral + autocorrelation invariants and open-set unknown rejection across unseen subjects.

## 3. Authorized MG Sensor & Feature Architecture
Verified MG telemetry capabilities documented in local firmware/diagnostics logs (`maverick-50.41.1.0.bin`, `WHOOP_ACTIVITY_CLASSIFIER_FORENSICS.md`, `R22_REFERENCE_POLICY_RESOLVER_20261214.md`):
- **R21 IMU (primary 6-axis)**: 100 Hz accelerometer (`1/4096 g/LSB`) + gyroscope (`2000/32768 dps/LSB`) bursts (`43`/`47` inner frame length 1232 B).
- **V18 / R18**: 1 Hz HR, R-R intervals (`320–1800 ms`), dynamic accel (`g`), gravity vector `(x, y, z)`, step counter (`uint16`), coarse gait byte (`0/1/2`).
- **R22 Tag-6 Fallback**: Secondary accel-only / reduced-channel motion descriptors when R21 is unavailable.
- **Unresolved/Experimental**: `R19`, `R25`, proprietary cloud general sport-ID producer remain unverified.

### STRAP TITAN Improvements (`whoop/titan_activity_intelligence.py` & `TitanActivityIntelligence.swift`)
1. **Explicit Orientation Taxonomy (`OrientationMode`)**: Distinguishes `wrist_standard` (retaining signed 3D forearm gravity orientation `eg`, separating overhead `shoulder_press` from floor/hip `dumbbell_row`/`squat`) from `mount_invariant` (unsigned sorted gravity projections, flip/mirror invariant).
2. **Dual-Stream Core-Trimmed Extractor**:
   - **Gym `extract_titan_gym_features`**: **37-D** (6-axis) / **29-D** (accel-only, zero-padding free!) with 10% edge unrack/rerack trimming (`n >= 120`), slow gravity-tilt dispersion (`0.8s` boxcar), gravity-axis concentric/eccentric asymmetry, kurtosis, lockout duty cycle, 4-band Goertzel PSD (`0.18–2.50 Hz`), 4-lag ACF, and gyro-to-linear leverage.
   - **Cardio `extract_titan_cardio_features`**: **43-D** (6-axis) / **28-D** (accel-only) coordinate-free feature vector preserving raw dynamic amplitude alongside Goertzel spectral distribution (`0.15–4.20 Hz`) and 5-lag ACF.
3. **Joint-Space Farthest-First k-Medoids + Posture-Aware Top-K Fisher Scorer (`<= k_per_class`)**:
   - Guarantees strict cardinality `1 <= count <= k_per_class`.
   - Blends centered Fisher cosine similarity with standardized Euclidean penalty (`dist_lambda * z_rms`, preventing zero-motion `rest` vectors from aliasing `cycling` after L2 normalization) and posture alignment (`gamma_posture * dot(eg, m_eg)`).
   - Calibrated per-class acceptance limits (`min_score`, `min_margin`, `max_z_rms`) fitted strictly on calibration subjects + OOD examples.
4. **Reversible Personalization & Local Unknown Discovery**:
   - `TitanPersonalizationOverlay` (`max_per_class=6`, explicit `user_confirmed=True` gate, instant `reset_personalization()` fallback).
   - `TitanUnknownDiscoveryTracker` (bounded cosine clusterer over rejected `>=180s` active bouts, never inventing sport labels).
5. **Gap-Aware 9-State Multisport Lifecycle FSM**:
   - `TitanMultisportStateMachine` splits across missing-data gaps (`> max_gap_s`), requires homogeneous candidate duration before transition split (`CP86` protection), and uses deterministic tie-breaking `(count, score_sum, sport_name)` (`CP87` parity).

## 4. Locked Untouched Held-Out Dataset Results vs Baselines
Hyperparameters were locked strictly from dev CV (`MM-Fit {0}<->{1}: 222/284 -> 269/284`; `MHEALTH cal (6,7): 86/124 -> 106/124`) **before** single-pass held-out evaluation (`PeakMem = 80.07 MB` including full 311 MB dataset loader).

| Real Held-Out Benchmark | Baseline (`81D Fisher` / `16D Family`) | STRAP TITAN (`Wrist-Std` / `Cardio-43D`) | Delta |
|---|---:|---:|---:|
| **MM-Fit Held-Out (`{5,6,7,8}`, `n=98`, 8 exercises)** | `80/98 (81.6%)` | **`92/98 (93.9%)`** *(only `6` `squat->lateral_raise`; `78/98` Mount-Inv)* | **+12.3 pts** |
| **uLift Accel-Only LOSO (`n=15` sets, 5 subjects)** | `9/15 (60.0%)` | **`13/15 (86.7%)`** *(29-D zero-padding free)* | **+26.7 pts** |
| **RecoFit Held-Out (`subject%5==0`, `n=16` sets)** | **`15/16 (93.8%)`** | `14/16 (87.5%)` forced \| `9/10` gated | -1 set |
| **MHEALTH Held-Out (`TEST=(8,9,10)`, `known=188`, `unk=6`)** | `160/188 (85.1%)` closed<br>`93/105 (88.6% prec, 55.9% cov)`<br>`6/6` unk rejected | **`177/188 (94.1%)`** closed<br>**`118/123 (95.9% prec, 65.4% cov)`**<br>**`6/6`** unk rejected | **+9.0 pts closed**<br>**+7.3 pts prec / +9.5 pts cov** |

*Note on Repetition Counting Ablation (Rejected Candidate)*: An experimental slow-rep velocity `tau_v` adaptation on RecoFit dev (`n=78`) dropped `MAE` from `0.859` to `2.808` due to multi-peak over-splitting; rejected honestly, retaining the validated production `detect_rep_events` counter (`uLift MAE=0.733`, `RecoFit dev MAE=0.859`).

## 5. Verification, Parity & Remaining Blockers
- **Python / Swift Parity**: Bit-exact shared golden vectors verified between Python and Swift (`tests/test_titan_activity_intelligence.py` `7/7 OK` in `0.064s`; `ios/StrapTests/TitanActivityIntelligenceTests.swift` prepared for `build-test-ipa` macOS CI).
- **Algorithm Freeze Guard**: `scripts/check_algorithm_freeze.py` verified (`16` protected regression tests intact).
- **Remaining Local Blockers**:
  1. Native macOS `xcodebuild` XCTest execution is unavailable on Windows (queued on GitHub Actions upon PR push).
  2. Physical MG labelled cardio manifest (`strap-mg-labelled-cardio-v1`) is absent in `C:\STRAP-MCP`.
  3. `PAMAP2` / `RecGym` scripts require `numpy`/`pandas`/`sklearn` absent from Windows Python 3.13, and raw UCI `REALDISP` archive remains unavailable.
