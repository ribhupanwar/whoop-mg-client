# STRAP Firmware Deep Research V4 — Deduplication Ledger & Strictly New Findings (`2027-01-01`)

**Base:** PR `#776` (`fe66c0f8f15416f9871aef3bdcadb5c572778d5f`)  
**Firmware Analyzed:** `maverick-50.41.1.0.bin` (`1,734,960 B`, SHA-256 `74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80`, rebase `0x49000`). **No binary equivalence is assumed with `50.44.1.0`.**  
**Governance:** `docs/ALGORITHM_FREEZE.md` preserved. Zero personal raw rows, IDs, MACs, tokens, or proprietary weights committed. Active backup PRs `#764`–`#773` untouched. Zero protected physiological scoring changes.

> **Evidence-Class Note:** Separate on-device telemetry streams (`R18` HR/RR, `Type-40` BLE live RR, `R21` IMU, `R26` PPG) are **NOT independent clinical references**. Agreement between `R18` and `Type-40` validates cross-transport PDAF uncertainty calibration, NOT clinical ECG/PSG accuracy.

---

## 1. Deduplication Ledger

| Discovery / Area | Classification | Basis |
|---|---|---|
| R18 34 constant bytes (`13, 52, 57–60, 75–95, 96=0x01, 102–104, 109–111`) | `ALREADY_KNOWN` | `V18_FULL_112BYTE_CENSUS_AND_REV11_PROOF_20261212.md` (3.37M frames) |
| SpO₂ Beer-Lambert line & `0x04/0x08` mutex; `CH1=Green`, `CH2/3=Red/IR` | `ALREADY_KNOWN` | PRs `#716`, `#722` |
| R26 autoencoder `MSE < 0.0005` & `0.03 g` skip | `ALREADY_KNOWN` | PRs `#716`, `#722` |
| PDAF `ln(Var_PDAF[Hz²])` formula & `60·exp(lv/2)` | `ALREADY_KNOWN` | PR `#776` (`fe66c0f8`) |
| `heartRateAlt` lag retraction; Stress legacy `model_version=1` EMA root cause | `ALREADY_KNOWN` | PRs `#775`, `#776` |
| `mHealth` / `RecoFit` activity benchmarks | `ALREADY_KNOWN` | V1–V3 reports |
| `MAX86176` `MEAS1..MEAS7` static init register values (`0x165e20..0x165f9c`) | `GENUINELY_NEW` | Section 2.4 |
| Red vs IR static slot assignment (`0x100ace30` vs `0x100ad47c`) | `BLOCKED` / `UNRESOLVED` | Both `MEAS2_LEDB` & `MEAS3_LEDB` = `0x6a` (`53.0 mA`); board wiring absent |
| `SpO2` 30-byte sliding ring (`0x58ec6..0x58ee2`) & midpoint dev (`0.204%`) | `GENUINELY_NEW` | Section 2.5 |
| Genuine vs zero-AC fallback `SpO2 == 98` per reading | `UNRESOLVED` | Wire byte carries no flag; R26 exact overlap only `n=26` (`95–97`) |
| Cross-stream `Type-40` live RR PDAF calibration (`n=98,349`) | `GENUINELY_NEW` | Section 2.1 (separate BLE stream, NOT clinical ECG) |
| 1-s HR jump volatility by PDAF `sq` (`n=125,802`) | `GENUINELY_NEW` | Section 2.2 |
| R21 IMU vs PDAF `sq` (`n=197` lag-0 exact) | `GENUINELY_NEW` (negative) | Section 3 (fixed nested-cursor bug) |
| Absence of respiratory strings in `50.41.1.0` | `GENUINELY_NEW` (negative, bounded) | Section 3 — does **NOT** prove absence of an estimator |
| `inner[57..60]` hardcoded `0` in `50.41.1.0` serializer (`0x4f380..0x4f388`) | `GENUINELY_NEW` (negative) | Section 3 |
| `inner[24..27]`, `inner[32]`, `inner[105..108]` shared HR-tracker struct copy | `GENUINELY_NEW` | Section 2.3 (`0x6042a..0x60470`) |
| Motionless-awake vs sleep contrast at `accel <= 0.01 g` (`n=78,407`) | `GENUINELY_NEW` | Section 2.6 (clock-proxy caveat) |
| `50.44.1.0` binary equivalence; PSG/diary motionless-awake labels | `BLOCKED` | Absent locally |

---

## 2. Genuinely New Findings

### 2.1 Cross-Stream `Type-40` Live RR PDAF Calibration (`n = 98,349` matched seconds)
*(Separate transport stream validation — NOT clinical ECG/PSG validation.)*
- `signalQualityLogVariance` predicts `|HR − Type40_RR_HR| > 10 bpm` at **`AUC = 0.8728`** (`r = 0.4882`).
- Aggregate fixture: `tools/research/v4_pdaf_independent_fixtures.json`.

| Tier (`pdaf_uncertainty_tier`) | `log_var` Range | `n` | Mean PDAF `σ_HR` (bpm) | Observed `Type-40` RMSE (bpm) | `>10 bpm` Rate |
|---|---|---:|---:|---:|---:|
| `calibrated_band` | `<= -5.2` | `51,134` | **`4.319`** | **`4.456`** | `1.28%` |
| `elevated_dispersion` | `(-5.2, -4.5]` | `30,577` | `5.157` | `13.258` | `14.35%` |
| `high_dispersion` | `(-4.5, -3.5]` | `12,386` | `7.907` | `21.299` | `35.06%` |
| `multimodal_jump_risk` | `> -3.5` | `4,252` | `14.812` | `32.394` | `71.33%` |

### 2.2 Second-to-Second HR Jump Volatility (`n = 125,802`, independent of RR)
- `<= -5.2` (`n = 52,665`): `mean |ΔHR| = 0.277 bpm`, **`0.00%`** jumps `>= 3 bpm`.
- `(-5.2, -4.5]` (`n = 34,745`): `0.585 bpm`, `0.25%`.
- `(-4.5, -3.5]` (`n = 18,980`): `0.745 bpm`, `2.11%`.
- `> -3.5` (`n = 19,412`): `0.747 bpm`, **`2.73%`**.

### 2.3 Shared HR-Tracker Output Struct (`50.41.1.0`, `0x6042a..0x60470`)
- `inner[24..27]` (`+0xa3c`, `packedCardiacStateWordRaw`), `inner[32]` (`+0xa41`, `opticalQualityRaw`), and `inner[105..108]` (`+0xa44`, `log_tracker_variance`) are populated together from the same HR-tracker output struct (`sp+0x58`, `sp+0x52`, `sp+0x68`).

### 2.4 `MAX86176` Static Register Init Table (`50.41.1.0`, `0x165e20..0x165f9c`)
- `MEAS1`: `SEL=0x00`, `LEDA=0x0e (7 mA)`, `LEDB=0x1c (14 mA)`
- `MEAS2`: `SEL=0x38`, `CONF1=0x1a`, `CONF2=0x1a`, `CONF3=0xba`, `LEDA=0x04 (2 mA)`, **`LEDB=0x6a (53.0 mA)`**
- `MEAS3`: `SEL=0x00`, `CONF1=0x19`, `CONF2=0x1a`, `CONF3=0xbf`, `LEDA=0x04 (2 mA)`, **`LEDB=0x6a (53.0 mA)`**
- `MEAS4..6`: low-current/alternate channels (`LEDB=0x06`, `0x04`, `0x00`).

### 2.5 `SpO2` 30-Byte Sliding Buffer (`0x58ec6..0x58ee2`) & Midpoint Smoothness
- Firmware shifts a 30-byte history ring (`r4+0x1d → r4+0`), counting valid entries in `[70, 100]` (`sub #0x46; cmp #0x1e`).
- Across the `primary-archive` `800k s` tail, `SpO2 == 98` (`n = 199`) exhibits the **lowest** adjacent midpoint deviation (**`0.204%`** vs `95: 0.274`, `96: 0.328`, `97: 0.294`, `99: 0.362`, `100: 0.229`; `dev >= 2% = 1.01%`).

### 2.6 Motionless-Awake vs Sleep Contrast at Identical `dynamicAccelG <= 0.01 g` (`n = 78,407`)
- `01:00–05:00 IST` (night proxy, `n = 64,893`): `HR = 70.71 bpm`, `sq = -5.1715`, `RR cov = 95.01%`, `live BLE = 0.00%`.
- `11:00–21:00 IST` (day proxy, `n = 13,514`): `HR = 87.18 bpm` (`+16.47`), `sq = -4.6415` (`+0.530`), `RR cov = 56.00%` (`-39.01 pp`), `live BLE = 1.78%`.
- *Caveat:* Circadian clock is a proxy, not PSG/diary ground truth.

---

## 3. Negative Findings & Explicit Corrections
- **Respiratory string scan (corrected conclusion):** An exhaustive scan of `maverick-50.41.1.0.bin` (`1,734,960 B`) for `breath`, `brpm`, `respir`, `rsa_`, `_rsa`, `inhale`, `exhale`, `apnea` returned **`0` hits**. **Correction:** Absence of ASCII log strings does **NOT** prove absence of an on-band respiratory estimator (stripped, unnamed, or indirect signal-processing code could exist); it is strictly negative string evidence.
- **`inner[57..60]` permanently zeroed in `50.41.1.0` serializer (`0x4f380..0x4f388`):** Written directly from `r6 = 0`.
- **R21 IMU vs PDAF `sq` (`n = 197` exact lag-0, fixed nested-cursor bug):** Uncorrelated (`r = 0.0279` accel RMS, `r = -0.0025` gyro RMS; log-transformed `r = 0.1281` / `0.0900`).

---

## 4. Unresolved Questions & Blockers
1. **Red vs IR static slot assignment (`0x100ace30` vs `0x100ad47c`):** Both `MEAS2_LEDB` and `MEAS3_LEDB` equal `0x6a` (`53.0 mA`); board schematic / LED-pin mapping is absent.
2. **Per-sample `SpO2 == 98` fallback disambiguation:** Zero-AC fallback carries no wire flag; R26 exact-second overlap was `n = 26` (all `95–97`).
3. **Clinical reference validation:** Requires independent ECG/PSG and diary labels overlapping `primary-archive`.
4. **`50.44.1.0` firmware binary:** Absent locally; no binary equivalence assumed.
