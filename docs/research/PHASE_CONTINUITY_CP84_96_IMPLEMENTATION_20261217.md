# STRAP Continuous Activity Continuity Improvements (CP84–CP96 & CP105)

**Date:** 2026-12-17  
**Base Commit:** `9a36571b` (`origin/main`)  
**Scope:** Implementation and verification of evidence-backed CP84–CP96 continuity improvements from PR #663 (`525892b4`, `docs/research/STRAP_ACTIVITY_CONTINUITY_CP84_87_20261217.md`) plus the **CP105** post-gap window grid reset fix.

---

## 1. Implemented Changes (Python & Native Swift Parity)

Implemented in:
- [`whoop/continuous_activity_intelligence.py`](../../whoop/continuous_activity_intelligence.py)
- [`ios/Strap/Analysis/ContinuousActivityIntelligence.swift`](../../ios/Strap/Analysis/ContinuousActivityIntelligence.swift)

1. **Missing-Data Gap Isolation & Segment-Qualified HR Context (CP91–CP95):**
   - Track contiguous recording segments with `O(1)` boundary state (`seg_floor_idx` / `segFloorIdx` and `seg_id` / `segID`) whenever raw sample timestamp delta exceeds `max_pause_s`.
   - Truncate sliding windows at raw gaps even when `max_pause_s < 30` so windows never bridge missing-data outages.
   - Reset hysteresis (`lo_b`/`hi_b`/`latched_base`) and baseline adaptation state at gap boundaries so an active workout or stale HR baseline cannot bridge across an outage.
   - Bound `_refine_boundaries` / `refineBoundaries` lookups using the current segment floor (`min_seg_idx` / `minSegIdx`) and segment-qualified HR context rather than global archive context across outages.

2. **Post-Gap 15-Second Window Scan Grid Reset (CP105):**
   - Replaced blind `idx += step_s` advancement with gap-aware step scanning (`scan` from `idx + 1` up to `min(len(ordered), idx + step_s)` / `min(ordered.count, idx + 15)`).
   - Whenever a gap `> max_pause_s` occurs before or at the next scan step (including across consecutive gaps or intermediate short fragments), immediately stop at `scan`, reset segment state (`seg_floor_idx = scan`, `seg_id += 1`, `lo_b = scan`, `hi_b = scan`, `latched_base = None`, `last_ev_u = None`), and anchor `idx = scan` to sample offset `0` of the new segment.
   - Eliminates modulo-15 index phase drift from prior segments so every post-gap segment produces identical windows and sessions to evaluating that segment in isolation across all 15 alignment offsets and durations `119–150s`.

3. **Ordered Binary-Search Boundary Lookup & Empty-Range Guard (CP88):**
   - Replaced exact timestamp dictionary (`pos_map`) lookup in `_refine_boundaries` with ordered lower-bound search (`bisect.bisect_right` in Python; `lowerBoundUnix` in Swift).
   - Return `None` / `nil` cleanly when refined bounds collapse to an empty or clipped range within the current contiguous segment, preventing multi-second overlaps when exact boundary timestamps are omitted.

4. **Deterministic Equal-Score Sport Tie-Breaking (CP87):**
   - Normalized window aggregation tie-breaking in `_dominant_sport` / segment finalization using `(counts[k], round(conf_sums[k], 6), -first_idx[k], k.value)` instead of unordered dictionary/hash iteration order.

5. **Audited & Deferred Without Unvalidated Threshold Changes (CP86, CP89, CP90, CP96):**
   - **CP86 (alternating sport transitions):** Prototype hysteresis majority-shift dropped a 45s `pending_shift` tail (`0..434` vs `0..479`) and altered unannotated archive `7284D758` gap-session count (`35 -> 34`); deferred pending labeled transition ground truth.
   - **CP89 (terminal activity tail):** Deferred pending independent labeled ground truth separating genuine sport changes from brief late-session noise.
   - **CP90 (pre/post-confirmation pause accounting):** Prototype pause gating rejected one unannotated `7284D758` gap interval (`35 -> 34`) without rest-vs-unknown disambiguation; deferred pending independent ground truth.

---

## 2. CP84–CP96 Reproducer Verification (Before vs. After)

| Check | Before (`origin/main` / PR #663 reproducers) | After Implementation |
|---|---|---|
| `STRAP-diagnostics-7284D758` gaps (`45` gaps `> 90s`) | `18/45` gap-crossing sessions (`198,655` missing seconds spanned) | **`0/45`** gap-crossing sessions (`35` sessions, `0` overlaps) |
| `7284D758` contiguous controls (`45` windows) | `8` sessions baseline (`0` overlaps) | **`45/45` unchanged** (`8` sessions, `0` overlaps) |
| CP94 synthetic `4 x 120s` workouts separated by `300s` gaps | `1` bridged session | **`4` independent sessions** `[(0, 119), (420, 539), (840, 959), (1260, 1379)]` |
| CP88 omitted-boundary 6-case suite | `4/6` overlaps (`59s`, `60s`, `60s`, `30s`) | **`0s` overlap across all `6/6` cases** |
| CP84 equal-score tie (`PYTHONHASHSEED=1..8`) | Varied across hash seeds (`7` `indoor_cycling`, `1` `elliptical`) | **Deterministic (`1/1` unique output: `[('indoor_cycling', 0, 464)]`)** |

---

## 3. Regression Tests & Benchmark Suite (Post-Edit Observed Results)

- **Added Regression Tests:**
  - Python: [`tests/test_continuous_and_gym_intelligence.py`](../../tests/test_continuous_and_gym_intelligence.py) — `test_cp84_to_cp96_gap_isolation_lower_bound_and_tie_determinism`, `test_cp105_post_gap_grid_reset_all_offsets_durations_and_consecutive_gaps`
  - Swift: [`ios/StrapTests/ContinuousAndGymIntelligenceTests.swift`](../../ios/StrapTests/ContinuousAndGymIntelligenceTests.swift) — `testCP84ToCP96GapResetOrderedLowerBoundAndDeterministicTie`, `testCP105PostGapGridResetAllOffsetsDurationsAndConsecutiveGaps`
- **Python Continuous & Gym Suite (`python -m unittest tests.test_continuous_and_gym_intelligence -v`):** `Ran 19 tests in 31.058s` — **OK** (includes all `15` alignment offsets x `119..150s` durations, consecutive gaps, sub-window `max_pause_s=10` splits, and isolated-session equivalence).
- **Full Python Unit Suite (`python -m unittest discover -s tests -q`):** `Ran 1845 tests in 152.478s` — **OK** (`skipped=92`, `expected failures=6`, exit `0`).
- **Algorithm Freeze Guard (`python scripts/check_algorithm_freeze.py --base origin/main`):** **PASS** (`16 protected regression tests present`, exit `0`).
- **Static Swift Parity & Syntax Check:** **PASS** (`brace_delta = 0` across checked Swift files; native macOS `xcodebuild test` runs on GitHub Actions macOS CI, unavailable on Windows host).
- **Real & Synthetic Benchmarks (Post-CP105 Observed Results):**
  - **11 Real STRAP Workouts (`phase27_34_benchmark.py`):** `11/11 (100.0%)`, `start MAE = 166.8s`, `end MAE = 190.5s`, `latency = 91.1s`.
  - **Sleep / Daytime False Positives:** `Sleep FP (32.4h) = 0`, `Dec 11 12h Day FP = 2` (changed from `1` solely because resetting the grid at gap `1797003710` restores `shift=0` isolated equivalence on post-gap bout `1797003718..1797004204`, `strength_training`, `hr=93.2`, `acc=0.2334g`, `steps=178`; `10/15` alignment offsets emit it while prior unreset drift landed on a skipped offset), `Dec 12–13 27h Holdout det = 9`.
  - **Continuous Memory / CPU (`30,000s` >8.3h):** `time = 3142.8ms`, `peak = 4.33MB`, `det = 1`.
  - **MM-Fit 81D LOSO:** `735/752 (97.7%)`, family `738/752 (98.1%)`, nested gated `725/739 (98.1% @ 98.3% cov)`.
  - **MM-Fit 78D-CF Cross-Wrist (`sw_r n=173`):** `158/173 (91.3%)`.
  - **MM-Fit RepV2 (`n=684`):** `MAE = 0.84`, `+-1 = 634/684 (92.7%)`, `joint = 618/684 (90.4%)`.
  - **RecoFit All-5-Fold (dev-calibrated shadow):** `forced = 82/94 (87.2%)`, `RepMAE = 0.82` (Folds 1–4 fresh: `forced = 66/78 (84.6%)`, `RepMAE = 0.73`).
  - **uLift Unseen (`n=30`):** `81D acc = 26/30 (86.7%)`, `RepMAE = 0.83`, `+-1 = 28/30 (93.3%)`, `joint = 25/30 (83.3%)`.
  - **DSADS Held-Out (`n=68`):** `forced = 31/32 (96.9%)`, `gated = 24/24`, `unknown rejection = 36/36 (100.0%)`.
  - **MHEALTH:** `65D forced = 174/188 (92.6%)`, `unk_rej = 6/6`; `81D forced = 170/188 (90.4%)`, `unk_rej = 6/6`.
  - **Synthetic 12-Exercise (`n=36`):** `36/36 (100.0%)`, `rep MAE = 0.83`, `within +-1 = 36/36 (100.0%)`.
  - **Phase 24 Synthetic Ablation:** Full `36/36 (100.0%)`.

---

## 4. Safety & Constraints Preserved

- Protected Sleep, Recovery, Strain, HRV, Respiratory Rate, Temperature, Calories, BLE ACK semantics, and historical database retention are unmodified.
- Unvalidated classifiers remain shadow-only.
- No fabricated measurements or WHOOP classifier recovery claims.
