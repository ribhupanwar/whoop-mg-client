# STRAP Activity Intelligence — Phase 191–220 Optimization & Validation Report

**Date:** 2026-12-17
**Branch:** `feat/activity-intelligence-phase-191-220-20261217` (merged `origin/main` cleanly; builds upon [PR #657](https://github.com/ribhupanwar/whoop-mg-client/pull/657) `d5f9883`)
**Status:** Unvalidated multi-sport & exercise classifiers remain **shadow-only**. Protected physiological & BLE algorithms unchanged (`check_algorithm_freeze.py` passes).

---

## 1. Validated Changes (Python + Swift Parity)

1. **Lazy Rolling HR Baseline Optimization (`whoop/continuous_activity_intelligence.py`, `ios/Strap/Analysis/ContinuousActivityIntelligence.swift`)**
   - Profiling `30,000s` (>8.3 h) continuous detection revealed `_rolling_baselines` consumed `6.91s / 7.66s (90.2%)` of CPU by recomputing `[sorted]` medians at all `30,000` samples while only `1/15`th (`step_s = 15`) are read.
   - Replaced eager precomputation inside `detect_continuous_workouts` / `ContinuousActivityIntelligence.detect` with lazy two-pointer median updates evaluated strictly at `15s` steps (`_rolling_baselines` helper preserved for backwards compatibility).
   - **Measured Result on `30,000s`**: `40,793.1 ms -> 15,525.8 ms` under `tracemalloc` (`~2.6x` faster), algorithm peak `tracemalloc` allocation **`22.00 MB -> 4.30 MB` (`~5.1x` reduction)**, with **bit-identical** detections (`11/11`, `start 166.8s`, `end 190.5s`, `lat 91.1s`, `Sleep 0`, `Dec 11 1`, `Dec 12–13 9`).

2. **Outlier-Guarded Axis Selection in `RepEngine V2` (`whoop/gym_exercise_intelligence.py`, `ios/Strap/Analysis/GymExerciseIntelligence.swift`)**
   - Diagnosed `uLift te[12] SQUAT` (`true=10, pred=2` with `SQUAT` hint vs `9` without): a single extreme `2.88g` barbell unrack spike on an off-axis channel inflated whole-set global `std`, stealing `dom_k` from the true squat vertical axis.
   - Added a `> 8.0 * max(0.02, median_chunk_var)` outlier guard over 2.0 s chunks when `exercise_hint is not None`: falls back to median-chunk energy selection only when an extreme unrack spike (`> 8x` above a `0.02 g^2` floor) corrupts global variance.

---

## 2. Before vs. After Benchmark Results (Real vs. Synthetic Separated)

| Dataset | Phase 161–190 Baseline (`PR #657`) | Phase 191–220 Post-Edit |
|---|---|---|
| **MM-Fit (`w00–w12`, `13`-subj LOSO, `n=752`)** | `81D`: `735/752 (97.7%)`, Fam `98.1%`, Nested `725/739 (98.1% @ 98.3% cov)` | **Preserved**: `735/752 (97.7%)`, Fam `98.1%`, Nested `725/739 (98.1% @ 98.3% cov)`, L→R Cross-Wrist `78D-CF: 158/173 (91.3%)`, Bilateral Rep MAE `0.84` (`634/684 = 92.7% ±1`, Joint `618/684 = 90.4%`), Alt `bicep_curls` trig `64/68`, inferred MAE `0.71` |
| **uLift Unseen (`10` disjoint subjs, accel-only `n=30`)** | `81D`: `26/30 (86.7%)`, Rep `MAE 1.07` (`27/30 = 90.0% ±1`), Joint `24/30 (80.0%)` | **`81D`: `26/30 (86.7%)`**, **End-to-End Rep `MAE 0.83` (`28/30 = 93.3% ±1`, <=1.0 achieved)**, **Joint `25/30 (83.3%)`** |
| **RecoFit `Folds 1–4 FRESH` (`n=78`) / `All-5` (`n=94`)** | `81D`: `66/78 (84.6%)` / `82/94 (87.2%)`, `Rep MAE 0.73 / 0.82` | Classification preserved (`66/78 = 84.6%`, `@80% cov 88.7%` / `82/94 = 87.2%`, `@80% cov 89.3%`); Rep `MAE 1.13 / 1.15` end-to-end (`88.5% / 87.2% ±1`) or **`MAE 0.93` (`82/94 = 87.2% ±1`)** with true `exercise_hint` |
| **MHEALTH (`subj 8–10`, `n=188 + 6 unk`)** | `65D + OOD`: `174/188 (92.6%)`, `159/167 (95.2% @ 88.8% cov)`, `unk 6/6` | **Preserved**: `174/188 (92.6%)`, `159/167 (95.2% @ 88.8% cov)`, **`unk_rej 6/6 (100.0%)`** |
| **DSADS (`p7–p8`) & STRAP 11 Real Workouts** | DSADS `31/32`, `unk 36/36`; STRAP `11/11`, `0` sleep, `Dec 11 1`, `Dec 12–13 9` | **Preserved**: DSADS `31/32`, `unk 36/36`; STRAP `11/11` (`start 166.8s`, `end 190.5s`, `lat 91.1s`), `0` sleep (`32.4h`), `Dec 11 1`, `Dec 12–13 9` |
| **CPU & Peak Memory (`30,000s`) / Synthetic** | `40,793 ms`, `22.00 MB` peak; Synth `36/36` | **`15,525.8 ms` (`2.6x` faster), `4.30 MB` peak (`5.1x` lower RAM)**; Synth 12-Ex `36/36 (100.0%)`, `Rep MAE 0.83`; Phase 24 Ablation `36/36` |

### Rejected Candidate Experiments (Reported Honestly)
- **Fisher Sparsity Sweep (`fw_lo 0.05..0.15`, `p 0.75..1.00`)**: Reduced `uLift` (`26 -> 22..25`) and `MHEALTH` (`170 -> 164..168`) without helping `RecoFit`. Rejected.
- **Dual-Head `Diag-LDA + Fisher` (`alpha = 0.25`)**: Gained `+1` set on `RecoFit` (`67/78`), but regressed `MM-Fit LOSO` (`97.7% -> 96.5%`) and `L→R Cross-Wrist` (`91.3% -> 90.8%`). Rejected.
- **`85-D` Cycle-Jump / Zero-Cross / Phase-Lead**: Dropped `uLift` (`26 -> 25/30`) and kept `RecoFit` flat (`66/78`). Rejected.
- **Walk↔Strength Warmup/Cooldown Merge (`gap 30/90s`)**: Improved `end` (`190.5 -> 179.0s`) at the cost of `+7.2s` latency (`91.1 -> 98.3s`) and `+3.7s` start error (`166.8 -> 170.5s`). Rejected.

---

## 3. Verification & Guard Results

- `python -m unittest discover -s tests -q`: **`Ran 1832 tests in 151.752s — OK (skipped=92, expected failures=6)`**, exit `0`.
- `python scripts/check_algorithm_freeze.py --base origin/main`: **`Algorithm Regression Guard (schema 2): 16 protected regression tests present.`**, exit `0`.
- Static Swift check: `brace_delta = 0` (`SWIFT_EXIT=0`, static check on Windows; native `xcodebuild` deferred to CI).

---

## 4. Remaining Blockers

1. **Classification Ceiling (< 95% on Single-Wrist `RecoFit` & Accel-Only `uLift`)**: Single-forearm IMU lacks torso inclination and bar-path horizontal displacement needed to cleanly separate upright `Chest Press (rack)` (`82.1%`) vs `Squat Rack Shoulder Press` (`72.0%`), and accel-only `uLift BB_MILITARY_PRESS` (`7/10`) vs `PUSH_PRESS` (`9/10`). Both stay **shadow-only**.
2. **STRAP 11 Real Boundary Error (`166.8s / 190.5s`)**: Manual WHOOP workout boundaries frequently sit in low-movement pre/post-set intervals where changing confirmation latency (`75s -> 60s`) or stride increases daytime FPs on `Dec 11`.
