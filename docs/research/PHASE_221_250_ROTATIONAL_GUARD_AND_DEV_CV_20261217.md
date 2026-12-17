# STRAP Activity Intelligence Phase 221-250: Rotational Outlier Guard, Dev-Only Discrimination CV, and Memory Scope Audit (2026-12-17)

Baseline: PR #659 (`7b9293f4`) merged cleanly with `origin/main` (`d255e0e4`).

## 1. Root Cause & Fix: RecoFit End-to-End Repetition Regression

- **Symptom in PR #659 (`7b9293f4`)**: RecoFit end-to-end repetition MAE under OOF predicted exercise hints rose from `0.73` (Folds 1-4) / `0.82` (All-5) in `d5f9883` to `1.13` / `1.15`, despite true-hint RecoFit MAE remaining `0.73` / `0.82` and uLift improving to `0.83` (`28/30 = 93.3%` within `±1`).
- **Root Cause**: A single misclassified segment (`rf[54]`, true=`Squat Rack Shoulder Press`, `reps=15`) predicted as `Lateral Raise` had `use_rotational=True` (which uses unfiltered `raw_lin` rather than leaky velocity `vel`). Because `> 8.0 * med_d` chunk-outlier axis switching ran before checking `use_rotational`, an isolated unrack transient flipped `dom_k` onto an off-axis high-frequency channel (`18 -> 49` predicted reps, adding `+31` absolute error across 78 / 94 segments).
- **Fix (`whoop/gym_exercise_intelligence.py`, `ios/Strap/Analysis/GymExerciseIntelligence.swift`)**:
  - Evaluate `use_rotational` before computing `c_vars` and gate the `> 8.0 * med_d` off-axis switch with `if not use_rotational:` (`if !useRotational` in Swift).
  - Keeps the `> 8.0 * med_d` improvement on linear/velocity-integrated axes (uLift `0.83` MAE, `93.3% ±1` preserved) while restoring RecoFit end-to-end RepMAE (`0.73` Folds 1-4, `0.82` All-5).

## 2. Strictly Dev-Only Discrimination CV (Zero Held-Out Tuning)

To respect participant separation (`do not tune repeatedly against the same test subjects`), candidate features and non-linear classifiers were evaluated strictly on dev folds (`uLift DEV 10-subj n=30` internal LOSO and `RecoFit DEV-FOLDS(0,1) n=36`):

| Candidate | uLift DEV-10 (`n=30`) | RecoFit DEV-Folds(0,1) (`n=36`) | Decision |
|---|---|---|---|
| `RegFisher(f81_full)` (current) | `23/30` (`76.7%`) | `34/36` (`94.4%`) | **Retained** |
| `RegFisher(f81_trim 0.08..0.92)` | `26/30` (`86.7%`) | `33/36` (`91.7%`) | Rejected (hurts RecoFit dev) |
| `RBF-Ridge` | `24..25/30` (`80.0..83.3%`) | `29..32/36` (`80.6..88.9%`) | Rejected |

Because `f81_trim` and `RBF-Ridge` degraded `RecoFit DEV`, `RegFisher(f81_full)` was retained without touching held-out `RecoFit Folds 1-4` or `uLift UNSEEN`. Note that `Recofit` and `uLift` remain shadow-only below the `>=95%` classification target (`84.6%` / `86.7%`).

## 3. Continuous Timing Boundary Experiment (`fwd_walk`)

Testing symmetric forward active-second boundary extension inside `_refine_boundaries` on `All 11 Real` + `Dec 11 12h`:

| Setting | Detection | Start MAE | End MAE | Causal Latency | Dec 11 Daytime FP |
|---|---|---|---|---|---|
| `fwd_walk = 0s` (current) | `11/11` | `166.8s` | `190.5s` | `91.1s` | `1` |
| `fwd_walk = 45s` | `11/11` | `154.2s` | `179.8s` | `92.8s` | `4` (+3 FP) |
| `fwd_walk = 90s` | `11/11` | `187.0s` | `173.0s` | `76.7s` | `4` (+3 FP) |

Both `45s` and `90s` tripled daytime false positives (`1 -> 4`), so `_refine_boundaries` was left unchanged.

## 4. Lazy HR Baseline Parity & Honest Memory Scope

- **Python Bit-Equivalence**: Lazy window pointers inside `detect_continuous_workouts` match eager `_rolling_baselines` identically (`diffs=0`) on both contiguous (`1s` cadence) and gapped (`3s` cadence) streams (`test_lazy_hr_baseline_matches_eager_bit_for_bit`).
- **Python `tracemalloc` Measurement**: `30,000s` (`>8.3h`) continuous benchmark measures `time=2852.9ms` (untraced) / `15525.8ms` vs `40793.1ms` (`tracemalloc` ~2.6x speedup) and `peak=4.30MB` vs `22.00MB` (`~5.1x` allocation reduction).
- **Native iOS Memory Scope**: Executed on Windows (`no local Xcode/Instruments/iOS Simulator`). Python `tracemalloc` quantifies Python-path CPU/heap only and does **not** constitute native iOS Jetsam proof; native `xcodebuild` / XCTest / memory profiling runs via macOS GitHub CI and PR #646 bounds (`BandLink.retainedDeepFrames.suffix(512)`).

## 5. Post-Edit Verification Results

- **Python Unit Tests**: `1833` tests OK (`skipped=92, expected failures=6`).
- **Algorithm Freeze Guard**: `python scripts/check_algorithm_freeze.py --base origin/main` passed (`16` protected regression tests present).
- **Static Swift Parity/Brace Check**: 9 modified/related Swift files `brace_delta=0` (`xcodebuild` not run on Windows).
- **Real Datasets**:
  - `MM-Fit 81D LOSO`: `735/752 (97.7%)`, family `98.1%`, nested gated `725/739 (98.1% @ 98.3% cov)`
  - `MM-Fit 78D-CF CrossWrist (sw_r n=173)`: `158/173 (91.3%)`
  - `MM-Fit RepV2 (9 bilateral n=684)`: `MAE=0.84`, `±1=634/684 (92.7%)`, joint `618/684 (90.4%)`
  - `MM-Fit Alt bicep_curls (n=68)`: `MAE=0.71`, `±2=61/68`
  - `RecoFit Folds 1-4 FRESH`: `66/78 (84.6%)`, family `98.7%`, `@80%cov=88.7%`, **`RepMAE=0.73` (`±1 88.5%`)**, joint `58/78 (74.4%)`
  - `RecoFit All-5`: `82/94 (87.2%)`, **`RepMAE=0.82` (`±1 87.2%`)**, joint `71/94 (75.5%)`
  - `uLift UNSEEN (n=30)`: `26/30 (86.7%)`, **`RepMAE=0.83` (`±1 28/30 = 93.3%`)**, joint `25/30 (83.3%)`
  - `MHEALTH 65D`: `174/188 (92.6%)`, gated `159/167 (95.2% @ 88.8% cov)`, `unk_rej=6/6`
  - `DSADS (p7-8)`: `31/32 (96.9%)`, gated `24/24`, `unk_rej=36/36 (100.0%)`
  - `All 11 Real Continuous`: `11/11 (100.0%)`, `start=166.8s`, `end=190.5s`, `lat=91.1s`, `Real Sleep FP=0`, `Dec 11 Day FP=1`, `Dec 12-13 Holdout det=9`
- **Synthetic 12-Exercise Perturbed Benchmark**: `36/36 (100.0%)`, `RepMAE=0.83`, `±1=36/36 (100.0%)`.

## 6. PR #658 (Commit `47f307d9`) Checkpoints 25-26 Resolution

### CP25 — Global One-to-One Rep Ownership Across Adjacent Supersets
- **Reproduced Before Fix (`72ca6cad`)**:
  - Case A (`[1.0, 2.0, 3.0, 4.0, 5.0, 6.0]`): `2` sets, `total_reps=8` (`[[1.0, 2.0, 3.0, 4.0], [3.0, 4.0, 5.0, 6.0]]`).
  - Case B (`[1.0, 2.5, 4.0, 5.0, 6.0, 7.0]`): `2` sets, `total_reps=8` (`[[1.0, 2.5, 4.0, 5.0], [4.0, 5.0, 6.0, 7.0]]`).
- **Fix (`whoop/gym_exercise_intelligence.py`, `ios/Strap/Analysis/GymExerciseIntelligence.swift`)**:
  - Partition adjacent clusters in session time via half-open midpoint intervals `[s_lo, s_hi)` while keeping full padded windows (`w0_pad:w1_pad`) for inference context.
  - Added `< 0.35s` cross-boundary jitter deduplication attributing boundary events one-to-one to the owning cluster (`analyze_gym_session`, `analyzeSession`, and `partitionAdjacentSetRepTimestamps`).
- **Post-Fix Verification**: Case A `total_reps=6` (`[[1.0, 2.0, 3.0], [4.0, 5.0, 6.0]]`), Case B `total_reps=6` (`[[1.0, 2.5, 4.0], [5.0, 6.0, 7.0]]`), and `[1,2,3,3.45]` vs `[3.52,5,6]` jitter reconciles to `[3, 3] = 6` reps with minimum inter-set separation `>= 0.35s`.

### CP26 — Shadow Gym-Set Persistence Downward Corrections & Distinct Exercise Preservation
- **Root Causes in `HistoryDatabase.persistShadowGymSets`**:
  1. `PRIMARY KEY(source, start_unix)` collided in SQLite whenever distinct exercises shared the same rounded second.
  2. Matching used `abs(startUnix - cand.startUnix) <= 3.0` without checking exercise identity/overlap, conflating adjacent distinct superset sets (e.g., `benchPress @ 0..2` vs `squat @ 3..6`).
  3. Replacement preferred `cand.repCount > existing.repCount`, blocking higher-confidence, higher-provenance (`r21 > r22`), or explicit authoritative downward corrections.
- **Fix (`ios/Strap/Band/HistoryDatabase.swift`, parity helpers in `whoop/gym_exercise_intelligence.py`)**:
  - Non-destructively migrate `shadow_gym_set` to `PRIMARY KEY(source, start_unix, exercise)` while preserving existing rows.
  - Match only same-exercise sets within `<= 3.0s` (or `.unknown` <-> known with `>= 50%` temporal overlap), keeping distinct neighboring exercises separate.
  - Rank replacements via `authoritative == true` > `.unknown -> known` upgrade > source provenance (`r21 > r22`) > higher confidence (`> +1e-6`) > wider window duration (`> +0.5s`), allowing downward corrections while rejecting shorter/lower-confidence fragments and maintaining replay idempotence.
- **Post-CP25/26 Regression Suite**: `1,835` Python unit tests OK (`skipped=92, expected failures=6`), `check_algorithm_freeze.py` passed (`16` protected regression tests), 9 Swift files `brace_delta=0`, and all real benchmarks preserved (`MM-Fit 97.7%`, `RecoFit F1-4 MAE 0.73` / `All-5 0.82`, `uLift MAE 0.83`, `tracemalloc peak 4.30MB`).

## 7. PR #661 Audit Fixes (Checkpoints 32-34)

### CP32 — P0 SQLite Migration Lock (`HistoryDatabase.migrateShadowGymSetSchemaIfNeeded`)
- **Root Cause**: `SELECT sql FROM sqlite_master ...` stepped once to `SQLITE_ROW` and kept the statement handle open via deferred `sqlite3_finalize(st)` while `ALTER/CREATE/INSERT/DROP` executed, risking `SQLITE_LOCKED (6)` on `DROP TABLE shadow_gym_set_legacy`.
- **Fix**: Scoped the `sqlite_master` `SELECT` (and `persistShadowGymSets` read/delete statements) inside tight closures (`{ ... }()`) so `sqlite3_finalize` executes before subsequent DDL/DML inside `HistoryDatabase.init`'s atomic transaction. Added matching explicit `cur.close()` in Python `ensure_shadow_gym_set_table`.

### CP33 — Same-Exercise Disjoint Set Preservation
- **Reproduced Before Fix (`974b5036`)**: Two disjoint `bench_press` sets (`0..2s` and `3..5s`, each 3 reps, `0.90` confidence) collapsed to `[(3.0, 5.0, 'bench_press')]`.
- **Fix (`HistoryDatabase.shadowSetsMatch`, `_shadow_sets_match`)**: Replaced start-time-only same-exercise matching with overlap-aware set identity (`overlap >= 0.5 * min_dur` when `min_dur > 0`, or `<= 1.0s` start/end distance for zero-duration points), keeping distinct adjacent sets separate in both insertion orders and across replay while preserving downward corrections and source priority (`r21 > r22`).

### CP34 — Composite Keyset Pagination (`queryShadowGymSets` / `query_shadow_gym_sets`)
- **Reproduced Before Fix (`974b5036`)**: Persisting `bench_press @ 100s` and `squat @ 100s` with `limit=1` returned `squat @ 100s`, and `before_start_unix=100` returned `[]` (skipping `bench_press @ 100s`).
- **Fix**: Added `beforeExercise` / `before_exercise` composite keyset cursor `(start_unix < ? OR (start_unix = ? AND exercise < ?))` while preserving backward-compatible `start_unix <= before_start_unix - 1` semantics when `beforeExercise` is `nil`. Verified `limit=1` pagination yields `[squat@100, bench_press@100, bicep_curl@90]` with zero skipped or duplicated rows.
- **Post-Edit Verification**: `1,836` Python tests OK (`skipped=92, expected failures=6`), `check_algorithm_freeze.py` passed (`16` protected tests), 9 Swift files `brace_delta=0` (`xcodebuild`/XCTest not executed locally on Windows).

## 8. Merge Reconciliation & CP36-37 + Phase 251-280 Results

### Merge Conflict Resolution (`origin/main` @ `5553ef98`, PR #655)
- Merged latest `origin/main` cleanly into `feat/activity-intelligence-phase-221-250-cp25-26-20261217` with all CP25-34 fixes, legacy SQLite migration, and composite pagination tests intact.

### CP36 — Continuous Activity Label Propagation
- **Root Cause**: `AppStore.userFacingActivitySession` dropped provenance rank and confidence; `ActivityStore.mergeDetected` dropped identical `(startUnix, endUnix)` incoming sessions (`seen.insert`) before overlap reconciliation and broke overlap ties by duration/start instead of provenance; `AppStore.syncContinuousDetectedActivities` blocked higher-rank `R21` updates overlapping legacy `V18` baseline sessions.
- **Fix (`ios/Strap/Analysis/AnalysisTypes.swift`, `ios/Strap/ActivityStore.swift`, `ios/Strap/AppStore.swift`, Python parity in `whoop/continuous_activity_intelligence.py`)**:
  - Added optional backward-compatible `provenanceRank`, `confidence`, and `correctionID` on `ActivitySession` (`effectiveProvenanceRank` defaults to `1`).
  - Populated provenance rank (`3 = r21Primary`, `2 = r22Tag6Fallback`, `1 = unavailable`) in `AppStore.userFacingActivitySession` while preserving the shadow-only gate (`walking -> "walk"`, `running -> "run"`, unvalidated multi-sports -> `"workout"`).
  - Updated `ActivityStore.mergeDetected` and `AppStore.syncContinuousDetectedActivities` to rank `provenanceRank > durationS > confidence`, allowing delayed `R21` updates over `V18`/`R22` while rejecting stale `V18`/`R22` downgrades and preserving deletion tombstones.

### CP37 — Deterministic User Correction Identity
- **Root Cause**: `AppStore.userCorrectedActivityKind` relied on unordered `Dictionary` iteration over `±60s` `"band-<ts>"` keys and `HomeView` bypassed `AppStore` when writing edits.
- **Fix (`ios/Strap/AppStore.swift`, `ios/Strap/HomeView.swift`)**:
  - Kept legacy `"strap.detected.activity.labels.v1"` intact non-destructively while introducing overlap-aware `DetectedActivityCorrection` records (`strap.detected.activity.corrections.v2`) keyed by stable `effectiveCorrectionKey` with deterministic tie-breaking (`IoU > startDist > updatedAt > sessionKey`).
  - Hardened legacy `v1` fallback to exclude timestamps anchored to non-overlapping sessions, ignore timestamps past `session.endUnix`, pick strictly closest distance, and return `nil` on equidistant conflicting ties.

### Phase 251-280 Dev-Only Discrimination Probe (Strictly Disjoint Dev Folds)
- **Candidates Evaluated on `uLift DEV-10 (n=30)` & `RecoFit DEV(0,1) (n=36)`**:
  - Baseline `81D (cap_w=2.2)`: `uLift DEV = 23/30 (76.7%)`, `RecoFit DEV = 34/36 (94.4%)` **(Retained)**.
  - Candidate `85D (+q_dip, skew, par/perp RMS, p90 spread)`: `uLift DEV = 23/30 (76.7%)`, `RecoFit DEV = 33/36 (91.7%)` **(Rejected — RecoFit dev regression)**.
  - `81D (prior_wvar=0.15)`: `uLift DEV = 25/30 (83.3%)`, `RecoFit DEV = 33/36 (91.7%)` **(Rejected — RecoFit dev regression)**.
- **Preserved Historical/Held-Out Baselines (unchanged classifier/lazy paths)**: MM-Fit LOSO `97.7%`, Cross-wrist `91.3%`, RecoFit `F1-4 RepMAE 0.73` / `All-5 0.82`, uLift `RepMAE 0.83`, Continuous `11/11`, Sleep FP `0` (32.4h), Dec 11 FP `1`, Python `tracemalloc peak 4.30MB`.
- **Post-Edit Verification**: `1,837` Python unit tests OK (`skipped=92, expected failures=6`), `check_algorithm_freeze.py --base origin/main` passed (`16` protected tests), 11 Swift files `brace_delta=0` (native `xcodebuild`/XCTest not run on Windows).

## 9. Xcode 26 Swift CI Fix & Additional Dev-Only Experiments (Batch Continuation)

### Native iOS CI Failure Fix (`50024994686` on `974b5036`)
- **Inspected Failure**: `build-test-ipa` on Xcode 26.2 failed exclusively in `ios/Strap/Analysis/GymExerciseIntelligence.swift` on 10 lines:
  - Type-checker expression timeouts on dense `.map`/prefix-sum expressions at lines 883–887, 898–899 (`kinematicPCACycleInvariants16D`), and lines 1261, 1304, 1311 (`detectRepEventsInternal`).
  - Tuple/member key-path inference error at line 1392 (`keptEvents.map(\.returnS)`).
- **Fix**: Split those closures into explicit typed loops and sub-expressions (`bx/by/bz`, `ac`, `smooth`, `dynRange`, `{ $0.returnS }`, and `{ $0.dist }` / `{ $0.0 }` in `AppStore.swift` / `ContinuousAndGymIntelligenceTests.swift`) without changing any numerical formula or Python parity.

### Additional Phase 251-280 Dev-Only Hypotheses Evaluated & Rejected (`uLift DEV-10`, `RecoFit DEV(0,1)`)
- **Retained Baseline (`81D Reg-Fisher k=4`)**: `uLift DEV = 23/30 (76.7%)`, `RecoFit DEV(0,1) = 34/36 (94.4%)`.
- **Cycle-Phase `85Dc` (`RepEvent` concentric ratio, pre-onset dip, crest, cycle CV)**: `23/30 (76.7%)` | `34/36 (94.4%)` (**Rejected** — zero dev gain over `81D`).
- **Centroid granularity `k_per_class` (`k=2, 3, 6`)**: improved `uLift DEV` (`25..26/30`) but degraded `RecoFit DEV` (`32..33/36`) (**Rejected**).
- **Deterministic Spherical k-Means Sub-Centroids (`k=2..5`)**: `21..26/30` on `uLift DEV`, degraded `RecoFit DEV` to `31..32/36 (86.1..88.9%)` (**Rejected**).

### Fresh Post-Edit Verification
- `python -m unittest discover -s tests -q`: **`1837` tests OK (`skipped=92, expected failures=6`)**.
- `python scripts/check_algorithm_freeze.py --base origin/main`: **Passed** (`16` protected regression tests present).
- **Fresh Observed Benchmarks**: `MM-Fit 81D LOSO 735/752 (97.7%)`, `Cross-Wrist 158/173 (91.3%)`, `RecoFit F1-4 RepMAE 0.73` / `All-5 RepMAE 0.82`, `uLift UNSEEN 26/30 (86.7%, RepMAE 0.83)`, `MHEALTH 65D 174/188 (92.6%, unk_rej 6/6)`, `DSADS 31/32 (96.9%, unk_rej 36/36)`, `All 11 Real Continuous 11/11 (lat 91.1s, Sleep FP=0, Dec 11 FP=1)`, `30,000s tracemalloc peak 4.30MB`, `Synthetic 12-Ex 36/36 (RepMAE 0.83)`.
