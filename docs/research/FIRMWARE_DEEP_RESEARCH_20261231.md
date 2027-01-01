# STRAP Firmware Deep Research — Breakthrough Report (`2026-12-31`)

**Scope:** Evidence-driven audit of local WHOOP 5.0/MG firmware (`maverick-50.41.1.0.bin/.zbin`), WHOOP iOS IPAs (`5.75.0`, `5.78.0`, `5.83.0`, **`5.84.0`**), live telemetry archives (`diag_extracted`, `diag_nov28`, `primary-archive/history.sqlite`), and `origin/main` (`7dc91a3073c1dc44353881063eb71338ec3149b2`).  
**Governance:** `docs/ALGORITHM_FREEZE.md` preserved. Zero personal raw rows, device IDs, MACs, tokens, or proprietary weights committed. Zero access-control bypass, key extraction, or firmware modification. Active backup PRs `#764`–`#773` untouched.

---

## Phase 1 — Verified Artifact Inventory & Firmware `50.44.1.0` Availability

| Artifact | Availability | Size (bytes) | Verified SHA-256 |
|---|---|---:|---|
| `maverick-50.41.1.0.bin` | **LOCAL** (`C:\STRAP-MCP\firmware\`) | `1,734,960` | `74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80` |
| `maverick-50.41.1.0.zbin` | **LOCAL** (`C:\STRAP-MCP\firmware\`) | `1,152,584` | `1eddf82b2f97d28cad36baf494eae250130e2bd0fe54a538fca68593f8ff0c04` |
| `50.43.1.0` / **`50.44.1.0`** firmware binary | **BLOCKED (absent locally on C:–G:)** | — | — |
| `WHOOP-5.83.0-arm64.bin` (`build 805928`) | **LOCAL** (`C:\STRAP-MCP\diagnostics\`) | `218,610,240` | `c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e` |
| `WHOOP_5.83.0_decrypted.ipa` | **LOCAL** (`C:\STRAP-MCP\diagnostics\`) | `297,278,044` | `a75fbe2ffaab652472780369522724d3e5ebf04732675ebf7ed4abe6f1eba1b7` |
| **`WHOOP_5.84.0_decrypted.ipa`** (`build 817582`) | **LOCAL** (`C:\STRAP-MCP\diagnostics\`) | `304,463,304` | `7384d1d0d72c641dfd4dde4d4d6330a7d883fd4f8e96364a37c2893228f11151` |
| `history.sqlite` (`diag_extracted`, read-only) | **LOCAL (ro)** | `327,299,072` | `483,095` rows (`7.34 d`) |
| `history.sqlite` (`diag_nov28`, read-only) | **LOCAL (ro)** | `542,674,944` | `765,822` rows (`11.34 d`) |
| `history.sqlite` (`primary-archive`, read-only) | **LOCAL (ro)** | `2,067,349,504` | `2,503,129` R18 + `34,583` R26 + `197` R20/R21 + `418,866` live RR + `13,633` stress min (`38.70 d`, checkpoint `50.44.1.0`) |

> **Inventory Correction:** Prior `research/breakthrough_20261231/CHECKPOINT.md` stated `WHOOP_5.84.0_decrypted.ipa` was absent locally. That was **incorrect** — it exists at `C:\STRAP-MCP\diagnostics\WHOOP_5.84.0_decrypted.ipa` and was fully diffed here. Firmware `50.44.1.0` binary **is** genuinely absent locally (only captured telemetry from `50.43.1.0` and `50.44.1.0` sessions exists).

### Deduplication Ledger (Confirmed Prior vs New)
- **Already confirmed & merged on `origin/main` (NOT re-claimed):** `Type-40` direct `ms` RR units (`#720`), `0x54` `on_body` & `0x97` `charge_raw` decoders (`#722`/`#748`), `GET_DATA_RANGE` `0x22` ring geometry & `15*(total-behind)` (`#718`), R26 AE `MSE < 0.0005` & `0.03 g` skip gate (`#716`/`#722`), SpO₂ `0x04`/`0x08` mutual exclusion (`#716`/`#722`), `MAX86176` `CH1/CH2/CH3` & `0x100ae914` = HR tracking (`#722`), `R22` tag-6 & tag-8 opaque handling, `inner[32]` optical quality & `inner[97]` spectral peak bin decoding, `inner[56] & 0x10` `enable_rocky2` step selector trace (`#641`).
- **Open active backup/storage PRs (untouched):** `#764`–`#773`.
- **Open draft/feature PRs (untouched):** `#493`, `#716`, `#719`–`#721`, `#726`, `#739`, `#744`, `#755`–`#756`, `#758`, `#760`–`#763`.

---

## Ranked Breakthrough Findings (Strictly Deduplicated)

### Rank 1 — `signalQualityLogVariance` (`inner[105..108]`) Predicts HR↔RR Error at Holdout **AUC `0.9027` (`0.9705` in Sleep-2)**
- **Classification:** `NEW VERIFIED DISCOVERY` (prior doc `CLAUDE_NEON_SIX_FINDINGS_AUDIT_20261202.md` marked it *"not an independently validated physical quantity"*; `whoop/accuracy/quality.py` and `ios/Strap/Analysis/DataQuality.swift` did not consume it).
- **Sample & Split:** `n = 148,812` paired 1-in-10 strided R18 rows (`104,168` train / `44,644` chronological holdout; `23,937` sleep-2 holdout; `16,266` awake-0 holdout).
- **Holdout ROC-AUC for `|HR − RR_HR| > 10 bpm` (base rate `13.80%` overall, `6.25%` sleep-2):**
  | Feature | Holdout AUC (All) | Holdout AUC (Sleep-2) | Holdout AUC (Awake-0) |
  |---|---:|---:|---:|
  | **`signalQualityLogVariance` (`inner[105..108]`)** | **`0.9027`** | **`0.9705`** | **`0.7816`** |
  | `opticalQualityRaw` (`inner[32]`, `n=15,929` rich) | `0.7609` | — | — |
  | `dynamicAccelG` (`inner[33..36]`) | `0.7414` | `0.5596` | `0.6532` |
  | `psnrB` (`inner[100]`, rich) | `0.5986` | — | — |
  | `psnrA` (`inner[101]`, rich) | `0.5794` | — | — |
  | `hrQualityFlags` (`inner[28]`, rich) | `0.5227` | — | — |
- **Empirical `-5.2` Cliff on Holdout (`n = 44,644`):**
  - `< -5.2` (`55.2%`): `MAE = 2.410 bpm`, `>10 bpm` error **`0.02%`**.
  - `[-5.2, -4.5)` (`33.2%`): `MAE = 8.899 bpm`, `>10 bpm` error **`22.57%`** (**`1,128×` jump**).
  - `[-4.5, -3.5)` (`9.0%`): `MAE = 17.329 bpm`, `>10 bpm` error **`50.52%`**.
  - `>= -1.5` (`0.06%`): `MAE = 35.268 bpm`, `>10 bpm` error **`86.21%`**.
- **Bonus `opticalQualityRaw` Cliff (`n = 15,929` rich holdout):** `optQ == 255` (`80.1%`): `MAE = 4.029 bpm`, `>10 bpm` **`5.36%`** vs `optQ < 254` (`19.9%`): `MAE = 12.979 bpm`, `>10 bpm` **`37.03%`** (`6.91×` worse).
- **Limitations / Hypothesis Separation:** Confirmed empirically on a single-owner archive; **internal firmware formula for `inner[105..108]` is NOT yet traced to a specific producer** (could partially reflect beat-dispersion/HRV variance rather than pure optical SNR). Therefore **do NOT gate HRV/RR/Recovery scoring on `-5.2`** — surface as **shadow-only diagnostic telemetry** in `whoop/accuracy/quality.py` only!
- **Implementation:** Additive, non-gating diagnostic fields on `QualityReport` in an isolated PR off `origin/main` (zero protected-metric change).

### Rank 2 — `heartRateAlt` (`inner[29]`) Is a ~1 s Leading, Near-Zero-Bias HR Estimate in Sleep-2 (`68.13%` Holdout Win Rate)
- **Classification:** `NEW VERIFIED DISCOVERY`.
- **Sample & Split:** `86,853` paired rich strided rows (`25,146` disagreements = `28.95%`; **`25,111 / 25,146 = 99.86%`** occur in `sleepState == 2`).
- **Confirmed Evidence:**
  - `mean(RR_HR − heartRate) = +0.264 bpm` vs **`mean(RR_HR − heartRateAlt) = −0.037 bpm`** (`7.1×` smaller bias).
  - Lag cross-check (`77,249` contiguous sleep-2 rows): `MAE(|alt(u) − hr(u + lag)|)` minimizes at **`lag = +1 s` (`1.1486 bpm`)** vs `lag = 0` (`1.2312`) and `lag = −1` (`1.3961`), confirming `heartRateAlt` leads `heartRate` by `~1–2 s`.
  - When `|alt − hr| >= 2 bpm` (`n = 9,301`): `hr MAE = 6.907 bpm` vs **`alt MAE = 5.778 bpm`** (`−16.3%` error).
  - Holdout win rate: `68.91%` train / **`68.13%` holdout**.
- **Limitation:** Does NOT alter production `heartRate` (`inner[14]`) because `heartRate` is used across scoring pipelines and `0x100ae914` vs `inner[14]` requires multi-subject / ECG-referenced validation. Recommended for **shadow diagnostics & R26 benchmark alignment**.

### Rank 3 — `WHOOP 5.84.0` (`build 817582`) Diff: New `HandStillExercises.json` & `ProxyExercises.json`
- **Classification:** `NEW VERIFIED DISCOVERY` (0 prior references on `origin/main`).
- **Confirmed Evidence:** Full SHA-256 diff of `MotionTracking_V2DetectionCoreML.bundle` (`5.83.0` → `5.84.0`):
  - **28/28** CoreML `.mlmodelc`, `.centroids.bin`, `.class_names.json`, `.zscore.json`, and `sports.json` files are **byte-for-byte identical**.
  - **2 NEW plaintext JSON assets added:**
    - `HandStillExercises.json` (`10,809 B`, SHA-256 prefix `77b8c5c7938f3b06`): **`346`** exercises where the wrist remains nearly stationary (`24` overlap `ActivityClassifier.class_names.json`, `6` overlap `RepDetector.class_names.json`).
    - `ProxyExercises.json` (`29,056 B`, SHA-256 prefix `db7782715ca0aae0`): **`281`** exercise keys mapped to `1–3` nearest-motion proxy targets (`144` unique targets; **`144/144 = 100%`** present in `ActivityClassifier.class_names.json`).
- **Limitation:** Metadata/taxonomy only; encrypted `LMNE` models untouched. Useful reference for STRAP's open-set Strength Trainer / stationary-hand research.

### Rank 4 — `inner[56] == 0x10` (`enable_rocky2` SW-MLP Primary Step Mode) Is Now **`100.0%` Active** on Latest `50.44.1.0`
- **Classification:** `NEW VERIFIED DISCOVERY` (cross-version behavioral shift).
- **Evidence:** Older `earlier-archive` capture (`strap_firmware_utilization_matrix.json`) showed `2.70%` (`42,628 / 1,577,646`). Latest `50.44.1.0` archive (`primary-archive`): **`88,944 / 92,548 = 96.1%`** strided overall, and **`95,831 / 95,831 = 100.0%`** in the final `120,000`-second contiguous window (`3.87%` nonzero step deltas, mean `0.067 steps/s` ≈ `5,789 steps/day`).
- **Implication:** Step provenance code must treat `0x10` as a normal active firmware mode, not a rare edge case; never subtract counters across `0x00 ↔ 0x10` transitions.

### Rank 5 — `sleepState == 3` (`UP` / Wake-Pending) Exit Classifier: `69/69` (`100.0%`) — With Tautology Caveat
- **Classification:** `CONFIRMED OBSERVATION` (replicated on `35/35` chronological holdout across full `38.70 d`).
- **Evidence:** `acc_mean30 > 0.03 g` separates `3→0` (`n = 38`) from `3→2` (`n = 31`): `TP=38, FN=0, FP=0, TN=31` (`AUC = 1.000` all & holdout); `hr_mean30` independently achieves **`AUC = 0.9967` holdout** (`0.9809` all).
- **Scientific Caveat:** `acc_mean30 > 0.03 g` almost certainly mirrors the band's own `0xafbbc` `SLEEPFLAG` FSM exit threshold — **NOT independent PSG/diary final-wake ground truth**. `hr_mean30` provides orthogonal physiological confirmation.

### Rank 6 — `R26` Unseen 3.17-Day Holdout (`n = 8,029`) & `R21` Orthogonality (`r = 0.1406`)
- **R26 Holdout (`34,583` total rows; `34,581` unique unix seconds):** `0.03 g` gate held **`100.00%`** (`0` frames `> 0.03 g` in both `prior_26554` and `unseen_8029`). `morphology_pass == 1` rate replicated: **`62.79%`** (prior 12.91 d) vs **`61.44%`** (unseen 3.17 d). Saturation: `0.84%` vs `0.45%`. `flags == 128` (`25 Hz`): `100.00%`.
- **R21 (`n = 197` matched lag-0 with R18):** `184/197` normal `100/100`, `8/197` `99/99`, `5/197` `100/0` startup frames; `0` rail hits, `0` conflicts, `197/197` zero `gyro_bias_raw`. `R18 dynamicAccelG` correlates **`r = 0.8545`** with `R21 accel RMS`, but only **`r = 0.1406`** with `R21 gyro RMS` — proving wrist accel alone misses rotational exercise motion.

### Refuted Hypotheses (Preventing Bad Changes!)
1. **REFUTED: Dual-thermistor difference (`skinTempC − tempAux1C` / `tempAux2C`) is "more stable / better".** Across `40` sleep nights (`86,385` strided sleep-2 samples), subtracting `tempAux1C` or `tempAux2C` reduces within-night noise **but destroys even more between-night physiological variance** (`Var_between / Var_within`):
   - `skinTempC`: **`0.241`** (**BEST**)
   - `tempAux2C`: `0.190` (`r = 0.9474` with `skinTempC` during sleep)
   - `tempAux1C`: `0.164` (`r = 0.8885`)
   - `skin − aux2`: `0.133` (**−44.8% worse SNR**)
   - `skin − aux1`: `0.114` (**−52.7% worse SNR**)
   - **Action:** Keep raw `skinTempC` as the primary overnight metric. Use `skin − aux1` only as an optional ambient/off-wrist artifact covariate.
2. **REFUTED: `statusWord0..2` saturation nibbles (`bits 12..15`) explain R18 `SpO2 == saturated` (`0x80`).** Only **`1 / 3,047` (`0.03%`)** rich `SpO2 == saturated` rows had nonzero `sw0..sw2` saturation nibble. And **`0 / 260`** `SpO2 == 98` rows with `aux12` had `pdMeanA == 0` or `pdMeanB == 0` (`0 / 366` saturation nibble).
3. **Confirmed Limitation — `stress_minute` (`n = 13,633`):** `86.3%` (`11,769`) are `estimated: true` and `34.9%` (`4,754`) fall back to `HR-only`. Do not treat estimated minutes as HRV-measured stress.
4. **Confirmed Observation — `spectralPeakCPM` (`inner[97]`):** Only `4.43%` within `5 bpm` of HR (`r = −0.148`, `median |diff| = 59.16 bpm`), confirming it is **not** a heart-rate estimate (consistent with prior PPG motion-harmonic labeling).

---

## Phase 3 — Cross-Version Comparison

| Layer | Versions Observed | Verified Differences | STRAP Compatibility |
|---|---|---|---|
| Firmware binary | `50.41.1.0` (only binary local) | `50.43.1.0` / `50.44.1.0` binaries **absent** | Static producer diffs remain **BLOCKED** |
| Captured band behavior | `50.43.1.0` (`ble-diagnostics.log`) vs `50.44.1.0` (`primary-archive`) | `inner[56] == 0x10` shifted from `2.70%` (`earlier-archive`) to `100.0%` (latest 120k s); `SpO2 0x04/0x08` mutex & `0.03 g` gate invariant; `R26` `0.03 g` gate invariant | Safe; `step_source_provenance` handles both |
| Archive JSON schema | `diag_extracted` (`22–23` keys) → `diag_nov28` (`22–24`) → `primary-archive` (`22–31`) | Added `auxiliaryDiagnostics` (12B), `heartRateAlt`, `rrDeclaredCount`, `rrInvalidSlotMask`, `rrPaddingValid`, `statusWord*` | Backwards-compatible; older rows return `None` |
| WHOOP iOS IPA | `5.75.0` → `5.78.0` → `5.83.0` → **`5.84.0`** | `5.83.0 → 5.84.0`: **only** added `HandStillExercises.json` & `ProxyExercises.json` + localized strings; all 4 encrypted models & `sports.json` identical | Zero wire-protocol changes observed |

---

## Phase 4 — STRAP Implementation Cross-Reference (`origin/main` `7dc91a30`)

| Record / Field | Python (`whoop/`) | Swift (`ios/Strap/`) | Gap Found |
|---|---|---|---|
| `R18 signalQualityLogVariance` (`inner[105..108]`) | Decoded in `records.py:623`; **NOT in `quality.py`** | Decoded in `V18Record.swift:606`; displayed in `HealthView.swift:698`; **NOT in `DataQuality.swift`** | **Actionable (non-protected):** surface median + `> -5.2` count in `QualityReport` (implemented in PR!) |
| `R18 heartRateAlt` (`inner[29]`) | Decoded in `records.py:627` | Decoded in `V18Record.swift:613`; `NativeSensorSnapshot.swift:113` | Shadow diagnostic opportunity (`−16.3%` MAE on `>=2 bpm` sleep-2 diffs) |
| `R18 opticalQualityRaw` (`inner[32]`) | Consumed in `quality.py:207` | Consumed in `DataQuality.swift:35` | Note: `quality.py` checks `< 120`, but empirical error cliff starts at `< 254` (`37.0%` vs `5.4%` `>10 bpm`) — **keep existing `< 120` unchanged until multi-subject check** |
| `R18 rr_decl / rr_mask / rr_pad` | `rr_padding_valid` decoded | `rrDeclaredCount`, `rrInvalidSlotMask`, `rrPaddingValid` decoded | `0` mismatches / `0` nonzero masks across `147,969` rich strided rows |
| `R21` / `R22` / `R26` | Parity confirmed | Parity confirmed (`DataRangeResponse.swift`, `Gen5V22Record.swift`, `BandCommandResult.swift`) | `0x54` & `0x97` await live labeled read-only captures |

## Remaining Genuine Blockers
1. `50.43.1.0` / `50.44.1.0` firmware binaries (absent locally across C:–G:).
2. Live authorized read-only `0x54` / `0x97` captures (labeled on/off wrist and battery pack states).
3. `MAX86176` static Red vs IR ring-buffer mux mapping (`0x100ace30` vs `0x100ad47c`).
4. Firmware producer trace for `inner[105..108]` (`signalQualityLogVariance`) + multi-subject ECG/PSG ground truth.
5. macOS `xcodebuild` / `XCTest` runner for native Swift verification.
