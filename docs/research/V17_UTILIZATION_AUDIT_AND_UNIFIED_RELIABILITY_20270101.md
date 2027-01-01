# STRAP V17 — Discovery Utilization Audit, Unified Reliability Ablation & Runtime Integration

Date: 2027-01-01 · Base: `origin/main` (`7dc91a3073c1dc44353881063eb71338ec3149b2`, **independent PR**)  
Archive: `2,503,129` R18 seconds · `414,659` `Type-40` `live_rr_record` matched seconds (**NOT** clinical ECG) · `13,633` persisted `stress_minute` rows (`50.44.1.0` checkpoint; **no binary equivalence with `50.41.1.0` assumed**).

---

## Phase 1 — Complete Utilization Audit (`origin/main` + PRs `#774`–`#791`)

| Discovery / Field | Decoded (`main` / PR) | Py/Swift Parity | Runtime Consumer (`origin/main`) | Status / Gap |
| --- | --- | --- | --- | --- |
| `signalQualityLogVariance` (`inner[105..108]`) | `main` (`V18Record.swift:606`) | `#775`, `#776`, `#787` | Raw decimal only (`HealthView.swift:698`), CSV export | **Integrated (non-gating) in V17 `DataQuality.swift`** |
| `cardiacFlags` (`inner[25]`) bit 5 (`ch2 < 10.0`) | `main` (`V18Record.swift:601`) | `#784`, `#787` | None (CSV/hash only) | **Integrated (non-gating) in V17 `DataQuality.swift`** |
| `inner[25]` bit 0 (`== R26[73]`, IBI clamp/spread) | `main` (`cardiacContactBitCopyRaw`) | `#784`, `#791` | None (semantic fixed in `#791`) | **Explanatory counter in V17 `DataQuality.swift`** |
| `inner[25]` bit 6 (`>5` FFT peaks `> -10 dB`) | `main` (`cardiacFlags`) | `#784` | None | **Evaluated & excluded from linear score (collinear with `sq`/`b5`)** |
| `inner[25]` bit 7 (`|HR − FFT_peak| > 10 bpm`) | `main` (`cardiacFlags`) | `#782`, `#784` | None | **Evaluated & excluded from linear score (no AUC gain)** |
| `inner[26..27]` 5-byte FFT spectral burst stream | `main` (`aux12`) | `#783`, `#784` | None | Decoder ready in `#784`; no runtime UI consumer needed |
| `strapFitStateRaw` (`inner[73]` bits 2–3, `fit==2 == b25.b3`) | `main` (`V18Record.swift:428`) | `#778`, `#780` | `V18FirmwareReferenceEvidence` only | **Explanatory counter in V17 `DataQuality.swift`** |
| `inner[24]` bit 7 (direct `60/mean_IBI` fallback) | `main` (`aux12[0]`) | `#790` | None | **Explanatory counter in V17 `DataQuality.swift`** |
| `inner[24]` bit 2 (HR warmup counter `<= 9`) | `main` (`aux12[0]`) | V17 | None | **HR==0 dropout explanation in V17 `DataQuality.swift`** |
| `inner[24]` bit 6 (`>21/30` ring) | `main` (`V18ReferenceCardiacBit6.swift`) | `main` | Reference evidence only | Simpson's confounding confirmed in `#790` — do NOT flag |
| `Gen5V26Record` (`morphologyByte`, byte 74) | `main` (`Gen5V26Record.swift:13`) | `main` | `ArchivedSensorResearch`, `PhysiologicalFeatureProvider`, `VitalAccuracyV3`, `HealthView` | **Genuinely utilized on `main`** |
| `NativeSensorSnapshot.stepCadenceSPM` (`12,000 / raw`) | Fix in `#779` | `#779` | `HealthView.swift`, motion telemetry | Awaiting merge of `#779` |
| `stress_minute` `model_version=1` EMA flag | `main` (`StressEngineV2`) | `#776` (`stress_provenance.py`) | Legacy rows un-migrated | Verified optical root cause in V17 Phase 3 |
| HR GBDT (`0x0b9c44`, 200 trees, 397→255 features) | Doc `#786`, `#788` | N/A | N/A | Clean-room architecture only; no weights extracted |

---

## Phase 2 — Unified Reliability Ablation & Day-Clustered 95% CIs

Cohort: `n_train = 207,329` (`12` days), `n_holdout = 207,330` (`28` days, `1`-day boundary overlap; positive rate `|R18.HR − Type40.RR_HR| >= 10 bpm`: `12.22%` train / `11.81%` holdout).

### 2.1 Feature Collinearity (Pearson `r`)
| Feature | `sq` | `mot` | `b0` | `b4` | `b5` | `b6` | `b7` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `sq` | `1.00` | `0.23` | `0.46` | `0.28` | **`0.57`** | **`0.60`** | `0.14` |
| `b5` | **`0.57`** | `0.13` | `0.33` | `0.15` | `1.00` | **`0.53`** | `0.08` |
| `b6` | **`0.60`** | `0.11` | `0.31` | `0.20` | **`0.53`** | `1.00` | `0.03` |
| `b0` | `0.46` | `0.18` | `1.00` | `0.12` | `0.33` | `0.31` | `0.01` |

*(`b3` / `fit==2` was `0 / 414,659` in `Type-40` — constant zero, excluded from correlation.)*

### 2.2 Chronological 50/50 Holdout & Day-Clustered Bootstrap (`200` resamples, `28` days)

| Model | Holdout AUC | Brier | `ΔAUC` vs `sq_only` | Day-Clustered 95% CI |
| --- | ---: | ---: | ---: | --- |
| `mot_only` | `0.73394` | `0.10391` | — | — |
| `sq_only` | `0.87818` | `0.07998` | `0.00000` | — |
| **`sq + b5`** | **`0.89663`** | **`0.07688`** | **`+0.01845`** | **`[+0.01386, +0.02357]` (med `+0.01891`, excl. 0)** |
| `sq + b6` | `0.87992` | `0.07963` | `+0.00174` | — |
| `sq + b0` | `0.87709` | `0.08070` | `−0.00109` | — |
| `sq + b4` | `0.87669` | `0.08013` | `−0.00149` | — |
| `sq + b7` | `0.87802` | `0.07998` | `−0.00016` | — |
| `sq + mot + b5 + b6` | `0.89429` | `0.07769` | `+0.01611` | vs `sq+b5`: **`[−0.00316, −0.00180]` (worse)** |
| `sq + mot + b5 + b6 + b0` | `0.89215` | `0.07850` | `+0.01397` | vs `+b5+b6`: **`[−0.00335, −0.00055]` (worse)** |
| `sq + mot + all_cf` | `0.89133` | `0.07860` | `+0.01315` | vs `sq+b5`: **`[−0.00667, −0.00379]` (worse)** |

### 2.3 Motion-Stratified Holdout AUC (`sq + b5` Wins in Every Band)
| Motion Band | `n` | Positive `%` | `sq_only` | **`sq + b5`** | `+b6` | `+b0+b3` | `all_cf` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `still (<=0.02 g)` | `152,701` | `7.42%` | `0.8937` | **`0.9109` (`+0.0172`)** | `0.9086` | `0.9073` | `0.9062` |
| `light (0.02..0.10 g)` | `45,315` | `23.62%` | `0.7936` | **`0.8206` (`+0.0270`)** | `0.8181` | `0.8153` | `0.8144` |
| `active (>0.10 g)` | `9,314` | `26.33%` | `0.7899` | **`0.8093` (`+0.0194`)** | `0.8013` | `0.7945` | `0.7935` |

### 2.4 Negative Findings & Sub-Tag Roles
- **Do NOT combine `mot`, `b6`, `b0`, `b4`, `b7`, or `b24.b7` linearly into the `sq + b5` score.** Strong collinearity makes every larger linear combination strictly worse (`95% CI < 0`).
- **`b24.b7` (`aux12` holdout `n_tr=3,402`, `n_ho=3,402`, `133` hits):** `sq+b5` `0.89044` vs `sq+b5+b24_7` `0.88872` (`−0.00172`) — keep strictly as an explanatory fallback counter (V15 showed `3.21×` error inside `(-5.2..-3.5, b5=0)`).
- **`b0` (`PPG_IBI_CLAMP_OR_SPREAD_FLAG`, V16):** still informative as a separate explanatory flag inside `sq × b5` strata (`(-5.2..-3.5, b5=0)`: `15.28%` vs `7.62%` = **`2.01×`**; `(<= -5.2, b5=0)`: `2.11%` vs `0.45%` = **`4.69×`**).
- **`R26` morphology (`n = 233` `Type-40` overlap — small `n` caveat):** `morph=1` (`n=172`) `6.40%` vs `morph=0` (`n=61`) `21.31%` (`3.33×`).

---

## Phase 3 — Dropout, Sleep, Activity & Stress Root-Cause Findings

1. **`HR == 0` sensor dropouts (`1,323 / 2,503,129` = `0.053%`, non-exclusive):**
   - `sq > -3.5`: **`1,323 / 1,323` (`100.00%`)**
   - `inner[25].b5`: `1,017` (`76.87%`)
   - `inner[24].b2` (HR warmup counter `<= 9`): **`543 / 565` (`96.11%`)** of all `aux12`-bearing dropouts
   - `skinTempC < 28 °C`: `413` (`31.22%`) · `b0`: `408` (`30.84%`) · `b24.b1` (±8g clip): `4` (`0.30%`)
2. **Sleep vs Awake vs Activity reliability tier distributions:**
   - Sleep (`sleepState == 2`, `n = 863,848`): `69.39%` `ultra_clean`, `19.45%` `clean_expanded` (**`88.84%` clean**), `9.13%` `degraded_b5`, `2.03%` `poor_sq`.
   - Awake (`n = 1,639,281`): `13.03%` `ultra_clean`, `25.59%` `clean_expanded`, `38.64%` `degraded_b5`, `22.75%` `poor_sq`.
   - Active (`>0.10 g`, `n = 337,660`): **`0.0%` `ultra_clean`**, `16.8%` `clean_expanded`, `35.2%` `degraded_b5`, `47.9%` `poor_sq`.
3. **Stress availability optical root cause (`13,633` persisted minutes):**
   - `hr_only_rr>=20` (`953` min, `57,066` s): only `14.6%` of seconds have `mot > 0.10 g`, **yet `sq <= -5.2` is only `6.6%`** (vs **`75.6%`** for `hrv_measured`), **`b5 = 78.6%` (`3.6×`)**, **`b6 = 58.7%` (`10.3×`)**, **`b0 = 40.0%` (`10.8×`)**.
   - Confirms that HR-only fallback on `rrBeats >= 20` minutes is physically driven by optical multimodality and IBI irregularity rather than clean RR being discarded. Zero Stress scoring changes made.

---

## Runtime Integration & Verification
- Wired non-gating `DataQuality.ppgReliabilityDiagnostics(_:)` into [DataQuality.swift](../../ios/Strap/Analysis/DataQuality.swift) (directly consumed by `DataQualityView.swift:114` and `MoreDetailViews.swift:97`), with exact Python parity in `whoop/accuracy/unified_reliability_diagnostics.py`.
- Zero protected algorithms modified; zero personal rows/IDs committed; macOS `XCTest` pending CI.
