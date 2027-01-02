# STRAP Firmware Deep Research V2 — Validation, Retractions & Parity Report (`2027-01-01`)

**Base:** PR `#774` (`73d29186224e1546f1d082967690394f7c34f4ad`)  
**Governance:** `docs/ALGORITHM_FREEZE.md` preserved. Zero personal raw rows, IDs, MACs, tokens, or proprietary weights committed. Active backup PRs `#764`–`#773` untouched. Zero production physiological scoring changes.

---

## P0 — `signalQualityLogVariance` (`inner[105..108]`) Multi-DB & Lead/Lag Validation

### 1. Dataset Overlap Audit
- `diag_extracted`: `483,095` rows (`7.34 d`) — **100% subset** of `diag_nov28` and `primary-archive`.
- `diag_nov28`: `765,822` rows (`11.34 d`) — **100% subset** of `primary-archive`.
- `primary-archive`: `2,503,129` rows (`38.70 d`) — **`1,737,307` strictly non-overlapping rows** after `diag_nov28`.

### 2. Independent Non-Overlapping Holdout Replication (`|HR − RR_HR| > 10 bpm`)
| Archive / Split | Paired `n` | Holdout AUC | Post-Prior Non-Overlapping AUC | Per-Day AUC (`n`, min / med / max) | Kept `< -5.2` `>10 bpm` (med / max) |
|---|---:|---:|---:|---|---|
| `diag_extracted` (stride 5) | `61,303` | **`0.9296`** | — | `9 d`: `0.8907 / 0.9146 / 0.9567` | `0.000% / 0.069%` |
| `diag_nov28` (stride 8) | `58,697` | **`0.9124`** | **`0.9026`** (post `diag_extracted`) | `13 d`: `0.8749 / 0.9101 / 0.9627` | `0.029% / 0.377%` |
| `primary-archive` (stride 10) | `148,812` | **`0.9027`** | **`0.9028`** (post `diag_nov28`) | `40 d`: `0.8155 / 0.9035 / 0.9825` | `0.000% / 0.091%` |

- **By Sleep State (`primary-archive`):** `state 0` (awake): AUC `0.7882` (base `24.24%`, kept `19.50%`, kept err `0.000%`); `state 1`: `0.9359` (kept `65.94%`, `0.063%`); **`state 2`: `0.9727`** (base `5.83%`, kept **`80.77%`**, `0.020%`); `state 3`: `0.9338` (kept `59.57%`, `0.000%`).
- **Missing-Value & RR-Suppression Bias:** `0` missing / `0` non-finite `signalQualityLogVariance` values across all `412,658` sampled rows. However, when **RR is present** (`n=100,000`), median `sq = -5.2341` (`42.94% >= -5.2`); when **RR is missing** (`n=90,391`), median `sq = -3.9177` (**`96.26% >= -5.2`**).

### 3. Alternative Thresholds (`primary-archive` Holdout, `n = 44,644`)
| Threshold | Kept Coverage | Flagged | Precision | Recall | F1 | Kept `>10 bpm` Error | Kept MAE | Flagged MAE |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `-5.2` | `55.20%` | `44.80%` | `0.3077` | **`0.9990`** | `0.4705` | **`0.024%`** | `2.410` | `11.529` |
| `-5.0` | `68.30%` | `31.70%` | `0.3908` | `0.8976` | `0.5445` | `2.069%` | `3.128` | `13.752` |
| **`-4.8`** | `81.22%` | `18.78%` | `0.4771` | `0.6494` | **`0.5501`** | `5.957%` | `4.177` | `16.521` |
| `-4.5` | `88.44%` | `11.56%` | `0.5435` | `0.4553` | `0.4955` | `8.500%` | `4.849` | `19.092` |
| `-4.0` | `94.17%` | `5.83%` | `0.6171` | `0.2605` | `0.3664` | `10.837%` | `5.515` | `22.350` |

*Interpretation:* `-5.2` acts as a **near-zero-false-negative floor** (`99.9%` recall, `0.024%` error in kept rows) at the cost of flagging `44.8%` overall (`19.2%` in sleep-2). `-4.8` maximizes F1 (`0.5501`). **Kept strictly as a non-gating diagnostic.**

### 4. Lead/Lag Test: Trailing/Contemporaneous Indicator (NOT Future Predictor)
`sq(t)` predicting `|HR(t+k) − RR_HR(t+k)| > 10 bpm` on contiguous `250k s` tail (`n = 127,576` all / `70,133` sleep-2):
- `k = -60 s`: `0.7137` | `-10 s`: `0.8206` | **`-1 s`: `0.9175`** (all) | **`0 s`: `0.9136` / `0.9758` (sleep-2)** | `+1 s`: `0.8758` / `0.9236` | `+2 s`: `0.8461` | `+5 s`: `0.8026` | `+10 s`: `0.7645` | `+60 s`: `0.7213`.
- **Conclusion:** Peaking at `k = -1..0 s` proves `signalQualityLogVariance` is a **causal trailing/contemporaneous quality summary**, not a forward predictor of future motion artifacts.

### 5. Swift/Python Parity Implemented
- Added matching `signalQualityLogVarianceAssessed`, `signalQualityLogVarianceElevated`, `signalQualityLogVarianceMedian`, and `signalQualityLogVarianceThreshold = -5.2` to `DataQuality.OpticalDiagnostics` + non-gating `Item` row in `ios/Strap/Analysis/DataQuality.swift` (zero scoring changes).

---

## P0 — `heartRateAlt` (`inner[29]`): **V1 CLAIM RETRACTED (Lag Artifact!)**

Testing `lag = -15..+3 s` against `RR_HR(t + lag)` across **two independent `~95k`-row contiguous blocks** reverses V1's `lag = 0` impression:

| Block | `best heartRate vs RR_HR` | `best heartRateAlt vs RR_HR` | `best heartRate (sleep-2)` | `best heartRateAlt (sleep-2)` |
|---|---|---|---|---|
| `block_0` (`n=90,481`) | **`lag = -6 s`, MAE `5.1314`** | `lag = -6 s`, MAE `5.2943` | **`lag = -6 s`, MAE `2.5126`** | `lag = -6 s`, MAE `2.8218` |
| `block_1` (`n=95,746`) | **`lag = -6 s`, MAE `4.1451`** | `lag = -5 s`, MAE `4.3612` | **`lag = -6 s`, MAE `2.3633`** | `lag = -6 s`, MAE `2.7112` |

- **Additional proof:** Across 3 independent blocks (`transition_edge n = 3,034 / 3,679 / 3,332`), `heartRate(u+1)` beats **both** `heartRate(u)` and `heartRateAlt(u)` (`8.480 / 9.885 / 9.149` vs `9.218 / 10.217 / 9.751`).
- **Conclusion:** Both `heartRate` and `heartRateAlt` trail instantaneous `RR_HR` by ~`5–6 s`. `heartRateAlt`'s apparent `68.13%` win rate at `lag = 0` was **purely a shorter trailing smoothing delay (~1 s less), NOT higher accuracy**. When lag-aligned, production **`heartRate` (`inner[14]`) outperforms `heartRateAlt` by `11–13%` in sleep-2**. Production `heartRate` preserved untouched.

---

## P0 — Sleep Termination (7 Manual Sleep Time Corrections, Non-Circular)

Evaluated strictly against `strap.sleep.time.corrections.v1` (`7` owner-confirmed sleep windows) without referencing band `sleepState`:
- **All 6 overnight manual wakes (`6.57–8.57 h`):** Post-wake 15-min stillness (`<= 0.03 g`) ranged **`52.44%–86.33%`**, and first sustained motion took **`37–549 s` (`0.6–9.2 min`)**. However, **all 6/6** showed simultaneous physiological shifts: `hr_rise_15m` **`+4.15` to `+21.98 bpm`**, `rr_drop_15m` **`−11.94%` to `−43.06%`**, and `sq_shift_15m` **`+0.021` to `+1.476`**.
- **Short session / prolonged stillness (`manual_6`, `1.13 h`):** **`99.89%` still** in first 15 min (`max_post60_still_run = 1,398 s = 23.3 min`), `hr_rise_15m = −1.75 bpm`, `sq_shift_15m = −0.169`, `rr_drop_15m = +8.11%`.
- **Implication:** Motion-only wake termination fails on prolonged post-wake stillness. Multi-signal evidence (HR rise + RR coverage drop + `sq` shift) complements explicit manual End Sleep / wake receipt guards (PR `#749`).

---

## P1 — Activity Intelligence (`HandStillExercises.json` & `ProxyExercises.json`)

- **`HandStillExercises.json` (`346` exercises):** Dominated by `BODY` (`130`), `OTHER` (`104`), `MACHINE` (`23`), `STABILITY_BALL` (`22`), `DUMBBELL` (`19`), `KETTLEBELL` (`12`). Categories: lower/bridge/thrust (`123`), stretch/pose/flow/mobility (`105`), plank/hold/isometric (`42`), cardio/erg/sled/carry (`27`). Only **`1`** exact single-token match in STRAP's existing gym/exercise catalogs — genuine coverage gap in isometric/mobility/erg stationary-hand classes.
- **`ProxyExercises.json` (`281` keys → `144` unique targets):** `223 / 281` keys are **not** in `ActivityClassifier.class_names.json`, and `144 / 144` targets **are** present — a clean taxonomy fallback map for long-tail exercises.
- **RecoFit check (`3` unique activities):** `Lateral Raise` matches `LATERALRAISE_DUMBBELL` (both `ActivityClassifier` and `ProxyExercises`). `Squat Rack Shoulder Press` and `Chest Press (rack)` have no exact normalized match. No duplicate classifier added.

---

## P1 — Stress Reliability (`13,633` rows — **ROOT CAUSE SOLVED**)

Exact provenance template breakdown across all `13,633` `model_version == 1` rows in `primary-archive`:
- **`7,180` (`HRV`, `est=True`)** → **ALL** carry `"; 3-min EMA smoothed"`.
- **`1,698` (`HRV`, `est=False`)** → **NONE** carry `"; 3-min EMA smoothed"`.
- **`4,588` (`HR-only`, `est=True`)** → **ALL** carry `"; 3-min EMA smoothed"`.
- **`166` (`HR-only`, `est=False`)** → **NONE** carry `"; 3-min EMA smoothed"`.
- **`1` (`unavailable`, `est=True`)** → `"band off wrist; no stress measured; 3-min EMA smoothed"`.
- **Root Cause:** An older pre-fix build conflated **3-minute EMA smoothing** (`|smoothed - raw| > 0.001`) with `estimated = true`. Current `origin/main` `StressEngineV2.swift:994-995` already fixed the writer (`estimated = false` preserved on smoothed rows), **but `StressEngineV2.swift:1182` never recomputes persisted `model_version == 1` rows**, locking the stale `86.3%` `estimated: true` flag into historical reads.
- **True `HR-only` fallback breakdown (`4,754 / 13,633 = 34.9%`, ALL `measuredDurationSeconds == 60`):**
  - `2,503` (`18.4%`, `src=historical v18`) **had `rrBeats > 0`** (median `16`, p95 `50`, including **`755` with `20–39` beats and `198` with `40+` beats**) but failed `Hrv.minCleanBeats` / RMSSD gate.
  - `2,251` (`16.5%`, `src=none`) had **`0` RR beats** (valid quiet/motion HR only).
- **Safe recommendation (no protected scoring change):** Bump/recompute `model_version` cleanly in a future reviewed Stress migration PR so legacy EMA-flagged rows are not misreported as `estimated: true`, and preserve `src=none` transparency for zero-RR HR-only minutes.

---

## Remaining Genuine Blockers
1. `50.43.1.0` / `50.44.1.0` firmware binaries remain absent locally (blocks static diff for `inner[105..108]` producer formula vs `50.41.1.0` `0x4f336/0x4f33a`).
2. `WHOOP` imported sleep CSV in `diag_nov28` does not overlap `primary-archive`'s unix window (`0` non-nap overlaps); expanding ground-truth wake validation requires newer exports.
3. No macOS `xcodebuild` / `XCTest` runner available in this Windows environment (Swift parity verified via static syntax/logic check; run native CI on GitHub Actions).
