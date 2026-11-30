# SIXTEEN 2.0.11 — ROUND 5 EXACT BIOMETRIC FORMULA INVESTIGATION

**Date:** 2026-11-29  
**Baseline:** [`SIXTEEN_BIOMETRIC_FORMULA_AUDIT.md`](file:///C:/Users/ribhu/whoop-mg-client/docs/SIXTEEN_BIOMETRIC_FORMULA_AUDIT.md) (commit `21c1bdf`)  
**Analyzed Binary:** `Payload/Sixteen.app/Sixteen` extracted from `Sixteen_2.0.11_decrypted.ipa` (`LC_ENCRYPTION_INFO_64 cryptid = 0`, 49,773,232 bytes, ARM64)  
> [!NOTE]
> Initial check on `Sixteen_Check\app\Sixteen` showed `cryptid = 1` (FairPlay-encrypted `__TEXT`), which was why Round 4 could not resolve `__TEXT,__const` or disassemble `__TEXT,__text`. All Round 5 disassembly and constant resolution was performed against the decrypted `cryptid = 0` binary from `Sixteen_2.0.11_decrypted.ipa`.

**Method:** ARM64 Capstone disassembly via orphaned `LC_DYLD_EXPORTS_TRIE` (`0x2c75350`) + `LC_FUNCTION_STARTS` (`0x2db1fe0`, 155,409 functions) + Swift `vgZ` getter / `vpZ` `__TEXT,__const` / `mov+movk+fmov` / literal-pool resolution.  
**Scope:** Research only. Zero STRAP production algorithm changes. Algorithm freeze verified (`16/16`).

---

## On-Device vs. Server Computation Statement

- **On-device computation — VERIFIED:** All five biometric engines (`recoveryScore`, `strainFromHrSamples`, `stressOf`/`stressLevel`/`stress3Of`/`sleepStressFromSamples`, `cleanedRmssdFromBeats`/`rmssdFromRr`, `restingHrFromSamples`/`resolveRestingHr`/`sleepingRestingHr`) execute full floating-point math locally in `__TEXT,__text` using `exp`, `log`, `sqrt`, and `pow` (`__TEXT,__stubs`).
- **Absence of server computation — PARTIAL / NOT PROVEN GLOBALLY:** While all 5 core scoring functions run 100% locally in ARM64 code, proving that *zero* server-side calibration, remote config overrides, or FocusScore backend sync exist anywhere in the app would require auditing all network endpoints (`URLSession` / `FocusScoreFormulaIOO` callers), which was outside this disassembly pass.

---

## 1. Recovery Score (`recoveryScore` & Helpers)

### Binary Evidence
| Symbol / Role | Virtual Address | Size |
|---|---|---|
| `recoveryScore(_:_:)` | `0x101473b70` | 5,528 bytes |
| `sleepFactor(_:)` (thunk `0x1014738d0` → body) | `0x101477a88` | 240 bytes |
| `recovery_combiner` (load / ACWR / muscular) | `0x101477b78` | 720 bytes |
| `hrv_z_helper` | `0x1014698a8` | 636 bytes |
| `rhr_temp_z_helper` | `0x101469b24` | 784 bytes |

### Confirmed Inputs & Outputs
- **Inputs:** `hrvMs` (with `HrvMetric` enum: `0="hrv"`, `1="hrv_sdnn"`, `2="hrv_watch_rmssd"`), `restingHr`, `skinTempC`, `sleepPerformance`, `prevDayStrain`, `strainTarget`, `acwr` (optional), `muscularReadiness` (optional), `journal` (`JournalRecoveryModifier`), `overnightMeanRrMs`, `dayKey`, `BiologicalProfile`, `NightlyPoint` history.
- **Outputs:** `RecoveryScorer.Result` containing `recoveryScore: Double?` (`0...100`), `autonomic`, `sleep`, `muscular`, `hrvZ`, `rhrZ`, `confidence` (`0` = low / `<2` nights or FirstNights, `1` = medium / `2..<28` nights, `2` = high / `>=28` nights), `driver`.

### Verified Formulas & Constants (from ARM64 disassembly)
1. **HRV z-score (`0x101473f28..0x101473fec`):**
   - `hrvZ = clamp((ln(hrvMs) - baseline_ln) / baseline_sigma, -3.0, +3.0)` (`bl log`, `fsub`, `fdiv`, clamp `[-3.0, 3.0]`).
   - `HRV_BASELINE_WINDOW_DAYS = 7` (`0x1013524b4`), `HRV_BASELINE_MIN_NIGHTS = 3` (`0x100007b4c`), `HRV_SIGMA_LN_DEFAULT = 0.12` (`0x1021959b0`), `HRV_SIGMA_LN_FLOOR = 0.06` (`0x1021959b8`), `SIGMA_MIN_NIGHTS = 14` (`0x1013524a0`).
2. **Autonomic Sub-Score (`0x101474270..0x1014746a8`):**
   - Available physiological signals (`"hrv"` weight `1.0`, `"resting_hr"` weight `0.5`, `"skin_temp"`) are normalized by dividing each component's weight by `total_weight` (`d8`).
   - Weighted z-composite `z_auto` is mapped through a logistic sigmoid:
     $$\text{autonomic} = \text{clamp}\left(\frac{100.0}{1.0 + \exp(-1.2 \cdot (z_{\text{auto}} + 0.27))},\ 0.0,\ 100.0\right)$$
     *(Verified constants: `0.27` @ `0x10210aca8`, `-1.2` @ `0x101474570`, `100.0` @ `0x101474610`.)*
3. **Sleep Factor (`0x101477a88`):**
   - Normalizes `p = (input > 1.0) ? input / 100.0 : input`, clamped to `[0.0, 1.0]`.
   - $$\text{sleepFactor}(p) = \begin{cases} 1.0 & p \ge 0.85 \\ (p / 0.85)^2 & p < 0.85 \end{cases}$$
   - `sleep_component = sleepFactor(p) * 100.0`.
4. **Load / ACWR / Muscular Factor (`0x101477b78`):**
   - `target = strainTarget ?? 8.0` (`fmov d0, #8.0`).
   - `excess = clamp(prevDayStrain - target, 0.0, 6.0)`.
   - `loadFactor = 1.0 - 0.05 * excess`.
   - If `acwr > 1.5` (`LOAD_ACWR_SPIKE = 1.5`): `loadFactor -= 0.1` (`LOAD_ACWR_COST = 0.1`).
   - `loadFactor = clamp(loadFactor, 0.3, 1.0)`.
   - `muscular = clamp(muscularReadiness ?? 1.0, 0.3, 1.0)`.
   - Returns `min(loadFactor, muscular)`.
5. **Component Weights (`vgZ` / `vpZ`):**
   - `W_SLEEP = 0.3` (`0x102197438`) in `RecoveryScorer` (and `0.25` @ `0x102198568` in secondary scorer); `W_MUSCULAR = 0.2` (`0x102197440`).
   - `BASELINE_DAYS = 30` (`0x102197410`), `EWMA_INPUT_WINDOW_DAYS = 60` (`0x1021959c8`), `EWMA_LAMBDA_28 = 2/29 ≈ 0.06896551724137931` (`0x1021959c0`).

### Confidence Level: **VERIFIED** (core formulas & constants); **INFERRED** (exact journal modifier delta inside `0x100200474`).
### Comparison vs. STRAP & Expected Benefit
- STRAP already uses lognormal `lnRMSSD` + RHR z-scores + sleep performance.
- Sixteen's quadratic sleep penalty below 85% (`(p/0.85)^2`) and logistic sigmoid `(100 / (1 + exp(-1.2*(z + 0.27))))` are cleanly documented; ACWR (`>1.5` → `-0.1` penalty) and `muscularReadiness` require RPE input not in STRAP's current scope.

---

## 2. Cumulative Strain (`strainFromHrSamples` & Helpers)

### Binary Evidence
| Symbol | Virtual Address | Size |
|---|---|---|
| `strainFromHrSamples(_:_:_:)` (thunk `0x10146ec28` → body) | `0x10147082c` | 764 bytes |
| `workoutStrain(_:_:_:_:_:)` | `0x10146ec2c` | 316 bytes |
| `strainToTrimp(_:)` (thunk `0x10146ebd4` → body) | `0x101470748` | 228 bytes |
| `combineStrains(_:_:)` | `0x10146ebd8` | 80 bytes |

### Confirmed Inputs & Outputs
- **Inputs:** `[HeartRateSample]` (`timestampMs`, `bpm`), `restingHR: Double`, `maxHR: Double` (requires `count >= 2` and `maxHR > restingHR`). `workoutStrain` filters samples to `[startMs, endMs]` first.
- **Output:** `StrainCurveResult?` containing per-sample `(timestampMs, cumulativeStrain)` rounded to 1 decimal place.

### Verified Formulas & Constants (`0x10147082c`, `0x101470748`, `0x10146ebd8`)
1. **Interval & HRR:**
   - `dt_min = (t_i - t_{i-1}) / 60000.0`; skips sample if `dt_min <= 0`, `NaN`, `inf`, or `dt_min > 5.0` (5-minute gap cap!).
   - `hrr = clamp((hr_i - restingHR) / (maxHR - restingHR), 0.0, 1.0)`.
2. **Banister TRIMP Integration:**
   - If `hrr >= 0.25`:
     $$\text{trimp}_i = dt_{\min} \cdot \text{hrr} \cdot 0.64 \cdot \exp(1.92 \cdot \text{hrr})$$
     *(Verified constants: `0.25` @ `0x1014709e0`, `0.64` @ `0x102138a80`, `1.92` @ `0x10213b2d0`.)*
   - If `hrr < 0.25`: $\text{trimp}_i = 0$.
3. **TRIMP ↔ Strain Mapping (`0–21` Borg-like scale):**
   - $$\text{strain}(T) = \text{round}_{0.1}\!\left(21.0 \cdot \left(1.0 - \exp\!\left(\frac{T}{-116.0}\right)\right)\right)$$
   - Inverse (`strainToTrimp`): clamps `s` to `[0.0, 20.9]`, returns `0.0` if `s <= 0`, else:
     $$T(s) = -116.0 \cdot \ln\!\left(1.0 - \frac{s}{21.0}\right)$$
   - `combineStrains(s1, s2)`: converts both via `strainToTrimp`, sums TRIMP, maps back via `21 * (1 - exp(sum / -116))`.
4. **RPE Bridge Constant:** `RPE_MIN_TO_TRIMP = 0.286` (`0x1021b4ee0`).

### Confidence Level: **VERIFIED** (100% of instructions decoded).
### Comparison vs. STRAP & Expected Benefit
- Sixteen uses Banister male-default TRIMP (`0.64 * exp(1.92 * HRR)`) with an explicit `HRR >= 0.25` gate and `5.0 min` sample-gap cap, mapped to `[0, 21]` with time constant `116.0`. STRAP's frozen strain curve is already independent; no production change needed.

---

## 3. Stress Score (`FocusScoreEngine` / `stressOf` / `stressLevel` / `stress3Of` / `sleepStressFromSamples`)

### Binary Evidence
| Symbol | Virtual Address | Size |
|---|---|---|
| `deriveFocusScoreInputs(_:_:)` | `0x1013540d0` | 248 bytes |
| `sleepStressFromSamples(_:_:_:_:)` | `0x10146b4ac` | 668 bytes |
| `stressOf(_:_:)` | `0x10146e8e4` | 232 bytes |
| `stressLevel(_:_:)` | `0x10146e9cc` | 520 bytes |
| `stress3Of(_:_:_:)` | `0x1014e5554` | 324 bytes |

### Verified Formulas & Constants
1. **`stress3Of(hr, rhr)` (`0x1014e5554`, WHOOP-style `0.3–3.0` scale):**
   - `excess = max(0.0, hr - rhr)`
   - $$\text{stress3} = \text{round}_{0.1}\!\left(\text{clamp}\!\left(0.3 + 2.7 \cdot \left(1.0 - \exp\!\left(\frac{\text{excess}}{-55.0}\right)\right),\ 0.0,\ 3.0\right)\right)$$
   - *(Verified: `STRESS_FLOOR = 0.3`, scale `2.7` @ `0x1021ba1e8`, tau `-55.0` @ `0x1014e55c8`.)*
2. **`stressOf(hr, rhr)` (`0x10146e8e4`, `0–100` scale):**
   - `clamp(round(((hr - rhr) / 30.0) * 100.0), 0.0, 100.0)`.
3. **`stressLevel(hrs, rhr)` (`0x10146e9cc`):**
   - Requires `hrs.count >= 3` and `rhr > 0`. Computes `mean_excess = mean(max(0, hr_i - rhr))`.
   - Bands: `< 10.0` → `0` (low), `10.0..<20.0` → `1` (medium), `>= 20.0` → `2` (high).
4. **`sleepStressFromSamples` (`0x10146b4ac`):**
   - Filters `[HeartRateSample]` to `[startMs, endMs]`, requires `count >= 3`, skips `dt_min <= 0` or `dt_min > 10.0`.
   - Accumulates minutes by `hr - rhr`: `<= 8.0` → low, `8.0 < Δ <= 18.0` → medium, `> 18.0` → high; rounds each to integer minutes.
5. **HRV Stress / Focus Smoothing Constants (`vgZ`/`vpZ`):**
   - `CENTRE_HALF_LIFE_NIGHTS = 14`, `SPREAD_HALF_LIFE_NIGHTS = 28`, `CENTRE_CLIP_SIGMA = 2.5`, `HALVED_RATIO = 0.6`, `DISAGREE_SCORE_HIGH = 80.0`, `DISAGREE_SCORE_LOW = 33.0`, `WATCH_SDNN_VALIDITY_MS = 1800000.0` (30 min).

### Confidence Level: **VERIFIED** (`stress3Of`, `stressOf`, `stressLevel`, `sleepStressFromSamples` formulas); **INFERRED** (how `FocusScore` blends HRV stress with screen-time `UnlockStats`).
### Comparison vs. STRAP & Expected Benefit
- Sixteen's instantaneous HR-above-RHR stress (`0.3 + 2.7*(1 - exp(-(hr-rhr)/55))`) is purely HR-based when RR is unavailable, whereas STRAP uses 5-min RR buckets (`StressWindows`).

---

## 4. HRV Calculation and RR Artifact Filtering (`cleanedRmssdFromBeats` & Helpers)

### Binary Evidence
| Symbol / Helper | Virtual Address | Size |
|---|---|---|
| `cleanedRmssdFromBeats(_:opts:)` (thunk `0x1014a3330` → body) | `0x1014a4898` | 684 bytes |
| `rr_clean_runs` (adjacency splitter) | `0x1014bb890` | 372 bytes |
| `rr_run_rmssd` (per-run filter + sum-sq) | `0x1014bafc4` | 796 bytes |
| `rmssdInWindow(_:centerMs:windowMs:)` | `0x1014a3334` | 300 bytes |
| `rmssdFromRr(_:)` | `0x10149fa58` | 660 bytes |

### Verified Processing Stages & Thresholds
1. **Beat Adjacency Run Splitting (`0x1014bb890`):**
   - Each `Beat` is `(timestampMs: Double, rrMs: Double)`.
   - Splits into contiguous runs whenever `| (t_i - t_{i-1}) - rr_i | > adjacencyToleranceMs`, where default `BEAT_ADJACENCY_TOLERANCE_MS = 250.0 ms` (`0x10219bd08`).
2. **Per-Run RR Validity & Ectopic Gate (`0x1014bafc4`):**
   - Default options: `minCleanRun = 6` (`IN_CLEAN_RUN_BEATS = 6`), `minRR = 250.0 ms`, `maxRR = 2000.0 ms`.
   - Rejects any beat where `rr` is non-finite, outside `[250.0, 2000.0]` ms, or flagged ectopic (`[Bool]` mask).
   - Only sub-runs with `length >= minCleanRun` (`6`) contribute consecutive differences `(rr_k - rr_{k-1})^2` to `total_sum_sq` and `total_pairs`.
3. **Final Aggregation (`0x1014a4898`):**
   - Default `minPairs = minCleanRun - 1 = 5` (if `opts.minPairs == nil`).
   - If `total_pairs >= minPairs && total_pairs >= 1`: returns `sqrt(total_sum_sq / total_pairs)`, else `nil`.
4. **Simple RR Path (`rmssdFromRr` `0x10149fa58`):**
   - Filters `rr` to `[300.0, 2000.0]` ms, requires `count >= 2`, returns `round(sqrt(mean((rr_i - rr_{i-1})^2)))`.
5. **Additional Resolved HRV Constants:**
   - `RMSSD_WINDOW_MS = 300000.0` (5 min), `RMSSD_MAX_RATIO = 0.2`, `WINDOW_MAX_MISSING_FRAC = 0.25`, `MIN_WINDOW_BEATS = 30`, `MEDIAN_BEATS = 11`, `LT_MIN_BEATS = 4`, `MODIFIED_Z_CUTOFF = 3.5`, `MAD_TO_SIGMA = 1.4826`, `MIN_CLEAN_PAIRS = 20`, `MIN_PAIRS_PER_MINUTE = 2`.

### Confidence Level: **VERIFIED**.
### Comparison vs. STRAP & Expected Benefit
- Sixteen's beat-timestamp adjacency check (`|(t_i - t_{i-1}) - rr_i| <= 250 ms`) + minimum 6-beat contiguous clean-run requirement prevents cross-gap consecutive-difference inflation. STRAP already isolates gaps in its frozen HRV pipeline.

---

## 5. Resting Heart Rate (`restingHrFromSamples` & Helpers)

### Binary Evidence
| Symbol | Virtual Address | Size |
|---|---|---|
| `restingHrFromSamples(_:[HeartRateSample])` (thunk `0x10146b748` → body) | `0x10146ca40` | 496 bytes |
| `restingHrFromSamples(_:[Double])` | `0x101498324` | 504 bytes |
| `resolveRestingHr(_:_:_:_:)` | `0x10146b74c` | 204 bytes |
| `sleepingRestingHr(_:)` | `0x10149f7e4` | 624 bytes |
| `quietSdnnSamples(_:_:restingHr:)` | `0x1014f157c` | 668 bytes |

### Verified Algorithms & Quality Gates
1. **`restingHrFromSamples([HeartRateSample])` (`0x10146ca40`):**
   - Requires `samples.count >= 30` (`cmp x19, #0x1e`).
   - Sorts all HR values ascending.
   - `k = (count > 49) ? (count / 10) : 5`; takes slice `[start .. count/2]` and returns `round(mean(slice))`.
2. **`restingHrFromSamples([Double])` (`0x101498324`) & `sleepingRestingHr` (`0x10149f7e4`):**
   - Filters finite values `> 0`, requires `count >= 10` (`cmp x8, #0xa`).
   - Sorts ascending and selects **10th percentile**: `sorted[Int(floor(Double(count) * 0.1))]` (`sleepingRestingHr` rounds to nearest integer).
3. **`resolveRestingHr` (`0x10146b74c`):**
   - Priority cascade: `primary (>0)` → `secondary (>0)` → `fallback (>0)` → `restingHrFromSamples(samples)` → `nil`.
4. **`quietSdnnSamples` (`0x1014f157c`):**
   - Filters Watch SDNN samples to `[WATCH_SDNN_MIN_MS, WATCH_SDNN_MAX_MS]` where nearest `HeartRateSample` within `300,000 ms` (`5 min`) satisfies `0 < hr <= restingHr + 12.0` (`QUIET_HR_MARGIN_BPM = 12.0`).
5. **RHR Baseline Constants:** `RHR_SIGMA_DEFAULT_BPM = 3.0`, `RHR_SIGMA_FLOOR_BPM = 2.0`, `EWMA_LAMBDA_28 = 2/29 ≈ 0.06896551724137931`.

### Confidence Level: **VERIFIED**.
### Comparison vs. STRAP & Expected Benefit
- Both STRAP and Sixteen extract overnight RHR from low-percentile/quiet-window HR and maintain 28-day EWMA + 60-night sigma baselines. No production change recommended.
