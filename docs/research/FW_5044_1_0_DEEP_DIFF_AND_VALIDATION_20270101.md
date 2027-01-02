# Firmware `50.44.1.0` vs `50.41.1.0` — Deep Physiological Diff, Telemetry Audit & Real-Data Validation (`2027-01-01`)

> **Scope & Safety:** Read-only physiological and telemetry interoperability comparison against `maverick-50.41.1.0.bin`. Security, authentication, bootloader/bypass mechanisms, cryptographic primitives, and protected asset extraction are **strictly excluded**. Zero proprietary binaries, model weights, SDK code, or personal sensor data are committed. Protected physiological algorithms (`docs/ALGORITHM_FREEZE.md`) remain untouched.
> **Important boundary:** Internal QP signal IDs (`Q_NEW` arguments such as `0x86`, `0x21`, `0x17`) are **NOT** promoted to BLE wire command opcodes or `BandHardwareEvent` wire enums without independent BLE wire-capture evidence.

---

## 1. Artifact Verification (`Phase 1`)

| Field | Baseline `50.41.1.0` | Target `50.44.1.0` (attached) |
| --- | --- | --- |
| Filename | `maverick-50.41.1.0.bin` | `50.44.1.0-bypass.bin` |
| Size | `1,734,960` bytes (`1,734,448` payload + `512` hdr) | `1,571,312` bytes (`1,570,800` payload + `512` hdr) |
| SHA-256 | `74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80` | `693bde4b6d7f813bae6f1f1cba4b544c85eb80df3b01d6e37626fea6a66db070` |
| Build Timestamp | `2026-07-29T18:10:29` | `2026-11-20T18:49:26` |
| Header Tag (`0x4c`) | `50.41.x.x` | `50.44.x.x` |
| Vector Table (`0x200`) | `SP=0x10009c40`, `Reset=0x0004a4d9` | `SP=0x10009c40`, `Reset=0x0004a7d9` |
| Exact VMA Mapping | `VA = file_off + 0x49000` (payload `0x200 → 0x49200`) | `VA = file_off + 0x49000` (payload `0x200 → 0x49200`) |
| Container Footer | `CII` (`0x1a7910`) | `CII` (`0x17f9d0`) |

- **Comparison validity:** Both images share the exact `512 B` header (`u32 LE` payload length at `0x04 == file_size - 512`), identical Cortex-M stack pointer, identical `0x49000` VMA base mapping (verified via literal-pool hits to `"Maverick main"`), and identical `CII` trailer. Physiological side-by-side comparison is valid.
- **Note on provenance:** The attached `50.44.1.0-bypass.bin` is **not** assumed to be an unmodified vendor release; no bypass or security patch internals were analyzed.

### Container Span Shifts (`50.41.1.0 → 50.44.1.0`)

| Landmark | `50.41.1.0` file offset | `50.44.1.0` file offset | Span Δ (vs prior landmark) |
| --- | ---: | ---: | ---: |
| `Maverick main` | `0x0afcf1` | `0x0c0011` | `+66,336 B` |
| `HeartKey` | `0x0c04d5` | `0x0d14c9` | `+3,284 B` |
| `SPO2` | `0x0d5791` | `0x0e8e1d` | `+9,880 B` |
| `STRAP_FIT_DETECTOR` | `0x108aff` | `0x11bfc3` | `-456 B` |
| `SLEEPFLAG` | `0x10ad1f` | `0x11e1e3` | `+0 B` |
| `PDAF` | `0x10afde` | `0x11e4a2` | `+0 B` |
| `EDMP` | `0x166924` | `0x13a5d8` | **`-260,112 B`** |
| `ble_maverick_model` | `0x16730b` | `0x13b023` | `+100 B` |

---

## 2. Physiological Version-Difference Matrix (`Phase 2` & `Phase 4`)

Every item carries an explicit deduplication status against `origin/main`, PRs `#774`–`#808`, V1–V38, and `Maverick_50_41`.

| Domain | Discovery / Subsystem | Status | Concrete Evidence (`50.41.1.0` vs `50.44.1.0`) |
| --- | --- | --- | --- |
| **A. Heart Rate** | `261.5 KB` HR model overhaul (`PDAF..EDMP`) — **PR `#786` 200-tree GBDT removed** | **`CHANGED_IN_50_44`** | **`50.41.1.0`'s 200-tree 12-bit residual HR GBDT (`0x0b9c44`, PR `#786`) is REMOVED in `50.44.1.0`:** `0x3efa1c3f` (`0.488497f`) `1 → 0`, `0xc177ed60` (`-15.4955f`) `2 → 0`, `0x41f16034` (`30.172f`) `2 → 0`, `0x0b9c44` `20 B` prologue `1 → 0`, `int 397` `1 → 0`. Flash drops `-261.6 KB` (`34/4,019` `64 B` blocks remain). |
| **A. Heart Rate** | Model A (`Conv1D + 52-unit LSTM`, `170`/`175` floats) & `hr_rnn_feature_map` | **`ALREADY_KNOWN` (shape) / `CHANGED_IN_50_44` (src+bounds)** | **Stage 2 P0 correction (dedup vs PRs `#797`, `#803`):** `170` mapped floats (`0x2a8 B`) and `175`-float `7×25` Conv1D window (`0x2bc B`, `0x960`/`0x9c4`/`0xfa`) **ALREADY existed** in `50.41.1.0` (`0x0acfb4 → 0x0bbae8`, `0x0acfca → 0x0bab28`), and Model A inference (`0x0babc8 → 0x0bfee8`) is **structurally identical** (`norm_mnemonic_sim = 1.0000`, `232/232` ins) with retrained weights (`1/1,754` `64 B` blocks shared, `113.0 KB` vs `112.9 KB`). **Genuinely changed in `50.44.1.0`:** (1) base feature producer shrank **`397` (`0x634 B`, `0x0b768c`) → `160` (`0x280 B`, `0x0be59c`)** (`-59.7%`); (2) mapper refactored from hardcoded struct loads (`0x0bbae8`) to an indexed `u16[170]` table (`160` base + `10` extra via `tbb`, `0x0c0e08`) with explicit `hr_rnn_feature_map entry out of range` bounds check. **No weights or index tables exported.** |
| **A. Heart Rate** | `Model D` temporal GBDT (`0x0aea18 → 0x0b5f64`) | **`ALREADY_KNOWN`** | Exact `20 B` code prefix match (`+30,028 B` shift). |
| **A. Heart Rate** | `PDAF` uncertainty estimator | **`ALREADY_KNOWN`** | `174` vs `174` normalized Thumb instructions (`sim = 0.9598`; differences solely branch/literal offsets); log block byte-identical. |
| **A. Heart Rate** | Symbolic entropy (`0x0ab5f0 → 0x0b2e10`) | **`ALREADY_KNOWN`** | Exact `20 B` match (`+30,752 B` shift). |
| **B. HRV / Resp** | Respiratory strings / estimator | **`EXTERNALLY_BLOCKED`** | Zero new respiratory strings or symbols found (`0` added/removed). |
| **C. Sleep** | `SLEEPFLAG` (`30 s` accumulator, `cmp r3, #0x1d`) | **`ALREADY_KNOWN`** | `282` vs `273` normalized instructions (`sim = 0.9441`); string block byte-identical. |
| **D. Optical / SpO₂** | `SPO2` estimator (`0x0a92e2..0x0a938c`) | **`ALREADY_KNOWN`** | Same `r4+0x20e` state write and `0xb0db8` estimator call; string block byte-identical. No Red/IR slot mux resolution. |
| **D. Optical / SpO₂** | `spo2_group_add` / `spo2_group_remove` config flags | **`GENUINELY_NEW`** | Persistent-config table entries at file `0x13b200` / `0x13b228` (`id=0x30 (48), default=1` and `id=0x32 (50), default=1`). |
| **D. Optical / SpO₂** | `VLED` supply check (`3.5 V` threshold) | **`GENUINELY_NEW`** | `0x054182`: `vmov.f32 s15, #3.500000e+00; vcmpe.f32 s16, s15`. Logs OK (`>=3.5 V`) or low-supply error event `(0x17, 5)` (`<3.5 V`). |
| **D. Optical / SpO₂** | Red LED defect diagnostic (`ANALYTICS_FLAG_BAD_LED_SIG`) | **`GENUINELY_NEW`** | `0x052a80..0x052ad6`: logs `"This strap is affected by the red LED issue"` and posts internal QP signal `0x86` (`payload[4] = 1`). |
| **D. Optical / SpO₂** | Six-channel optical `AGC` (`0.9659f`, `450000.0f`) | **`ALREADY_KNOWN`** | Both `0x0a4b3a → 0x0ac2fe` and `0x0a5712 → 0x0aced6` exact `20 B` matches (`+30,660 B`). |
| **E. Activity / Gym** | `WSBLE_CMD_SET_LIVE_STEPS` + timer | **`GENUINELY_NEW`** | `0x0743f8..0x074460` & `0x073848..0x0738a4`: min length `header + 5`, byte `[4] ∈ {0, 1}`, posts internal QP signal `0x21`, arms timeout timer `0x13` (`Live Steps timer expired`), adds deferred packet replacement & disconnect drop logs. **Firmware counterpart to `WHOOP 5.84.0` `LiveStepsSessionGate`.** |
| **E. Activity / Gym** | `IMU APEX boost` `inhibit` flag | **`CHANGED_IN_50_44`** | `0x098fc4..0x09902a` extends `50.41`'s `IMU boost reasons` (`V70`/`V71`) with explicit `inhibit` byte `[r4+0x8b]` and `pending` byte `[r4+0x8c]`. |
| **F. Wear / Temp / ECG** | `SIGPROC-WEAR-DETECT V5` (`skin_temp`/`hrc` log + **`-40.0f` sentinel guard**) | **`CHANGED_IN_50_44`** | Appends `, skin_temp = %f, hrc = %d` (`VA 0x1347a4`, ref `0x0aeb80`; `#0xaac` `skin_temp` appears twice at `0x0aea84`, `0x0aeb04`, both in log formatting). **Final audit refinement:** V5 retains all V4 literal thresholds (`[150.0, 130.0, 35.0, 110.0, 0.075, 0.4, 0.1]` at `0xae0c4..0xae0dc`) and adds a **new `== -40.0f` equality guard** at `0xadda0..0xadde6` (`vldr s15, [pc, #0x2e0]` (`-40.0f`); `vcmpe.f32 s18, s15; it eq; vldreq s26, [pc, #0x2a8]` (`0.001f`)) — `-40.0f` (`0xc2200000`) is absent within `±16 KB` of V4 `0x0a6548`. Whether `s18` (`[r3+0x20]`) is a temperature or optical-dB sentinel is **not proved** without full struct recovery. |
| **F. Wear / Temp / ECG** | `wear_detect_fast_event` config flag | **`GENUINELY_NEW`** | Config table entry at file `0x13b1d8` (`id=0x2e (46), default=0`). |
| **F. Wear / Temp / ECG** | `STRAP_FIT_DETECTOR` | **`ALREADY_KNOWN`** | `27` vs `27` normalized instructions (`sim = 0.9630`); string block byte-identical. |
| **F. Wear / Temp / ECG** | `ECG` raw-data default | **`GENUINELY_NEW`** | `0x0c878a..0x0c87ee`: when persistent config state is unset (`0`), defaults to `1` (`movs r4, #1` — raw ECG enabled by default). |
| **F. Wear / Temp / ECG** | `R17` HeartKey `inner[13..23]` | **`ALREADY_KNOWN`** | `0x09883a → 0x09e2da` (`16 B` exact) and `0x0c3720 → 0x0c85f4` (`24 B` exact). **`inner[23]` (`heartKeyStressRaw`) remains hardcoded `0x00`.** |

*(Also newly observed non-physiological hardware support in `50.44.1.0`: `RRQ36031` WLC driver alongside `PTX30W`, `DRV2625` register dump diagnostics; excluded from physiological scope.)*

---

## 3. Telemetry Record Semantics (`Phase 3` — `R16, R17, R18, R20, R21, R22, R26`)

| Record | Word Refs (`50.41 → 50.44`) | Observed Wire/Builder Change |
| --- | --- | --- |
| `R16` | `1 → 1` | No string or builder change observed. |
| `R17` (HeartKey) | `0 → 0` (`HeartKey`: `9 → 9`) | Exact `16 B` (`0x09e2da`) and `24 B` (`0x0c85f4`) match — `inner[23]` still hardcoded `0x00`; `inner[21..22]` `0xFFFF` sentinel unchanged; units remain proprietary (`EXTERNALLY_BLOCKED`). |
| `R18` | `5 → 5` (identical `8` strings) | No record format change observed; `diag_nov28` (`765,822` rows) decodes identically with `22` keys. |
| `R20` | `5 → 5` (identical `6` strings) | No string change observed. |
| `R21` | `5 → 5` (identical `6` strings) | No string change observed (matches V21 `50.44.1.0` capture validation `docs/research/V21_FW5044_CAPTURE_VALIDATION_20261213.md`). |
| `R22` | `2 → 2` (identical `2` strings) | No string change observed. |
| `R26` | `2 → 2` (identical `3` strings) | No string change observed. |

---

## 4. Real-Data Validation & Confirmed Firmware Cohorts (`Phase 5` + Stage 2 P0)

### 4.1 Confirmed Per-Session Firmware Cohort Inventory *(NO checkpoint guessing)*

| Cohort | Confirmed Source | Raw `R18` Rows (Sessions) | Notes |
| --- | --- | ---: | --- |
| **`50.41.1.0`** | `r22-batch-evidence.log`, `r22-runtime-candidates.log` (text only) | **`0` (`0`)** | No raw `R18` frames available locally (`EXTERNALLY_BLOCKED` for cross-fw comparison). |
| **`50.43.1.0`** | `live-sync-9325.jsonl` + `sync-name-test.log` (`15` `0x24` frames) + `ble-diagnostics.log` (`4,637` `sleepDetect` text lines) | **`0` (`0`)** | No raw `R18` frames available locally (`EXTERNALLY_BLOCKED` for cross-fw comparison). |
| **`50.44.1.0`** | `27` JSONL sessions with explicit `{"type":"marker","firmware":"50.44.1.0"}` (`1,361` frames) | **`278` (`10` sessions, `14..54`/sess)** | Also `237` live `0x2B` frames (`103` `len=1232` R21, `90` `len=2128` R20, `22` `len=1572` R26, `22` `len=228`). |
| **`UNATTRIBUTED_MIXED`** | `diag_nov28` (`765,822` R18 rows, `2026-11-16..2026-11-28`, `13` UTC day-buckets; `diag_extracted` `483,095` is a `100.0%` strict subset!) | `765,822` (`0` per-row fw tags) | **Stage 2 provenance correction:** First 5 days (`2026-11-16..2026-11-20`) **pre-date `50.44.1.0` build `2026-11-20T18:49:26`** — `diag_nov28` MUST NOT be attributed to `50.44.1.0`. |

### 4.2 Confirmed `50.44.1.0` Cohort (`n = 278` `R18` Rows, `10` Short Sync/Daytime Sessions)

- `HR > 0`: **`100.0%` (`278/278`)** · `RR > 0`: **`40.29%` (`112/278`)** · `inner[24].b7` direct-IBI fallback: **`3/278` (`1.08%`)**
- `sq` median: **`-3.262`** (`≤ -5.2`: **`16.91%`**) · `b0`: **`35.61%`** · `b5`: **`76.98%`** · `skinTemp` median: **`33.97 °C`**
- `STRAP_FIT_DETECTOR`: `{0: 278}` · `sleep_state_byte`: `{0: 179, 1: 99}` · `spo2_candidate_kind`: `{absent: 278}`
- **PDAF `sq` vs `HR / (60,000 / mean(RR))` (`109` valid pairs):**
  - Overall: `MAE = 8.53 bpm`, `median AE = 3.00 bpm`
  - **`sq ≤ -5.2` (`n = 47`):** **`MAE = 1.71 bpm`**
  - **`sq > -5.2` (`n = 62`):** **`MAE = 13.70 bpm`** (**`8.0×` higher disagreement** — *separate telemetry streams, NOT clinical ECG ground truth; unmatched short daytime/sync captures!*)
- **Cross-firmware verdict:** Matched `50.41.1.0` vs `50.43.1.0` vs `50.44.1.0` HR/RR/PDAF accuracy comparison is **`EXTERNALLY_BLOCKED`** (zero local raw `R18` frames for `50.41.1.0` / `50.43.1.0`, zero ECG/PSG reference).

### 4.3 `diag_nov28` Non-Overlapping Chronological Halves (`UNATTRIBUTED_MIXED`, NOT pure `50.44.1.0`)

- **Dataset overlap audit:** `diag_extracted` (`483,095` rows) is a **`100.0%` strict subset** of `diag_nov28` (`765,822` rows; `shared_unix = 483,095`, `282,727` extra unique seconds in `diag_nov28`). Results below use **only non-overlapping chronological halves of `diag_nov28`** (`382,911` R18 1 Hz rows each; zero overlap, zero personal values exported).

| Metric | `half1` (`n = 382,911`) | `half2` (`n = 382,911`) |
| --- | ---: | ---: |
| `HR == 0` dropouts | `151` | `80` |
| `signalQualityLogVariance` median (`≤ -5.2`) | `-4.941` (`36.44%`) | `-5.005` (`39.42%`) |
| `cardiacFlags` `b0` / `b5` | `23.40%` / `44.24%` | `21.94%` / `42.61%` |
| `skinTempC` median / `auxΔT` median | `33.19 °C` / `-0.800 °C` | `33.38 °C` / `-0.800 °C` |
| `psnrA` / `psnrB` availability | `100.0%` / `100.0%` | `100.0%` / `100.0%` |
| `spo2CandidateKind` (`absent` / `pct` / `sat` / `diag`) | `380,002` / `1,682` / `640` / `587` | `379,191` / `2,076` / `873` / `771` |
| `HR == 0` ROC-AUC: **`-skinTempC`** | **`0.7239`** | **`0.9975`** |
| `HR == 0` ROC-AUC: `|tempAux1C - tempAux2C|` (neg. control) | `0.4481` | `0.1807` |
| `HR == 0` ROC-AUC: `sq` *(circular w/ sentinel)* | `0.9998` | `0.9998` |

- **Interpretation & confounding:** Cooling skin temperature strongly separates `HR == 0` dropouts in both independent chronological halves (`0.7239` / `0.9975`, vs negative control `|Δaux| = 0.4481` / `0.1807`), consistent with off-wrist cooling and explaining why `50.44.1.0` added `skin_temp` + `hrc` observability to `SIGPROC-WEAR-DETECT V5`. `sq == 0.9998` is **contemporaneous/circular** with HR dropout and is not an independent predictor. **Not clinical accuracy.**

---

## 5. Complete Utilization Audit (`PR #774`–`#809`, `36` PRs)

| Category | Count | PRs | Production / Integration Status |
| --- | ---: | --- | --- |
| **Merged to `origin/main`** | `1` | `#795` | Active (CI timing-race fix). |
| **Swift + Python / Swift (`OPEN`)** | `10` | `#775`, `#776`, `#779`, `#780`, `#784`, `#787`, `#790`, `#792`, `#793`, `#807` | `#792` wires `sq × b5`, `b0`, `b24.b7`, `strapFitNonzero (1..3)`, `HR==0` directly into `DataQualityView.swift:114` & `MoreDetailViews.swift:97`. `#793` (`HRVQualityProvenance`, `cardiacFlags == nil` guard fixed in Stage 2) awaits `#792` merge before adding the `DataQuality.inspect` call. `#779` is standalone `NativeSensorSnapshot` cadence SPM bug fix. `#807` carries full Python+Swift `AutoDetectionMode` parity + P1 models (Swift edits awaiting macOS CI). |
| **Python-only (`OPEN`)** | `3` | `#774`, `#777`, `#778` | Research/diagnostic parity only (`#774` superseded by `#775`/`#776`/`#792`). |
| **Docs / Fixtures only (`OPEN`)** | `22` | `#781`–`#783`, `#785`–`#786`, `#788`–`#789`, `#791`, `#794`, `#796`–`#806`, `#808`–`#809` | Evidence ledger & clean-room architecture docs (no duplicate production code needed). |

---

## 6. Implementation Decision (`Phase 6`) & Remaining Blockers

- **No speculative production code changes:** None of `50.44.1.0`'s internal QP signals (`0x86`, `0x21`, `0x17`) are promoted to BLE wire command opcodes or `BandHardwareEvent` wire enums without live wire captures confirming packet framing. `R16–R26` formats remain compatible with `origin/main` decoders.
- **No protected algorithm changes:** `docs/ALGORITHM_FREEZE.md` is respected (`hr_rnn` weights/tables not extracted; `PDAF`/`SLEEPFLAG`/`STRAP_FIT_DETECTOR` unchanged).
- **Remaining externally blocked questions:**
  1. Live BLE wire capture confirming `WSBLE_CMD_SET_LIVE_STEPS` opcode ID, `red LED` (`0x86`) / `VLED` (`0x17, 5`) framed event IDs (if emitted over BLE at all).
  2. Physical Red/IR LED slot mux identity (`MEAS2_LEDB == MEAS3_LEDB == 0x6a`).
  3. Proprietary HeartKey `R17 inner[21..22]` units/scale.
  4. Clinical ECG/PSG ground truth & independent `50.44.1.0` vs `50.41.1.0` HR accuracy comparison on paired reference data.
  5. Exact runtime struct field identity of `s18` (`[r3+0x20]`) in `WEAR-DETECT V5`'s `-40.0f` guard and the `3.0f` scale factor in `0x0bf29c`.

---

## 7. Final Function-Level Physiological Coverage Audit (`50.41.1.0` → `50.44.1.0`)

> **Methodology & honesty boundary:** Automated `BL`-target function discovery (`VA = file_off + 0x49000`) across both read-only binaries, followed by normalized Thumb mnemonic similarity matching across the physiological `SIGPROC` band. Security, auth, bootloader bypasses, crypto (`SECG_PRIME_*`, `load cert`), proprietary model weights, and SDK internals are strictly excluded. **This audit does NOT claim 100% semantic understanding of all `3,109` functions in `50.44.1.0`.**

### 7.1 Denominator & Byte-Weighted `SIGPROC` Reconciliation

- Total `BL`-discovered code functions: `50.41.1.0` = **`2,748`** · `50.44.1.0` = **`3,109`** (**`+361`** net new functions, largely non-physiological drivers/security/WLC outside `SIGPROC`).
- Canonical `50.41.1.0` `SIGPROC` band (`VA 0x0a0000..0x0bf000`): **`341` functions, `126,738` bytes** (PR `#799`/`#804` Ghidra-canonical count is `345` / `126,512 B`; difference of `4` tiny/indirect entries arises from `BL`-only discovery vs Ghidra function boundaries).

| Classification (`50.41.1.0` → `50.44.1.0`) | Count | % Count | Code Bytes | % Bytes |
| --- | ---: | ---: | ---: | ---: |
| `EXACT_RELOCATED` (`sim ≥ 0.99`) | `284` | `83.3%` | `77,474` | `61.1%` |
| `NEAR_RELOCATED` (`0.88 ≤ sim < 0.99`) | `10` | `2.9%` | `9,614` | `7.6%` |
| `EXACT_TINY_STUB` | `1` | `0.3%` | `8` | `0.0%` |
| **Subtotal: Unchanged / Relocated** | **`295`** | **`86.5%`** | **`87,096`** | **`68.7%`** |
| `CHANGED_BEHAVIOR` (`0.50 ≤ sim < 0.88`) | `34` | `10.0%` | `17,946` | `14.2%` |
| `REMOVED_OR_MAJOR_REWRITE` (`sim < 0.50`) | `12` | `3.5%` | `21,696` | `17.1%` |
| **Total (`50.41.1.0` `SIGPROC` band)** | **`341`** | **`100.0%`** | **`126,738`** | **`100.0%`** |

### 7.2 Complete `12 / 12` `REMOVED_OR_MAJOR_REWRITE` Classification

| `50.41.1.0` VA | Size (B) | Callers (`50.41`) | Disposition in `50.44.1.0` |
| --- | ---: | --- | --- |
| `0x0b768c` | `8,044` | `0xacfb0`, `0xad326` | **Rewritten** → `0x0be59c` (`1,980 B`, `-75.4%`): `397`-float HR extractor pruned to `160` floats. |
| `0x0a6548` | `7,772` | `0xa2dce` | **Upgraded** → `0x0add0c` (`7,976 B`, `+204 B`): `SIGPROC-WEAR-DETECT V4 → V5` (`skin_temp`/`hrc` log + new `-40.0f → 0.001f` guard; V4 literal thresholds intact). |
| `0x0b6d0c` | `2,432` | `0xacf34` | **Rewritten** → `0x0bdebc` (`1,760 B`, `-672 B`): HR feature helper shrunk for `160`-float vector. |
| `0x0bbae8` | `1,340` | `0xacfc6` | **Refactored** → `0x0c0e08` (`212 B`): hardcoded `170`-float `hr_rnn` gatherer replaced by indexed `u16[170]` table + bounds check. |
| `0x0b979c` | `716` | `0xacf3e` | **Shrunk** → `0x0bee40` (`316 B`, `sim=0.4750`): HR feature helper. |
| `0x0b61f0` | `388` | `0xb86c8`, `0xb86de`, `0xb8710` | **Modified** (`best44=0x0bd7ec`, `sim=0.3228`): small VFP (`49` ins) HR helper. |
| `0x0abd94` | `280` | `0xa92ca` | **Modified** (`vfp=0`, `bls=15`): non-FP control/orchestration helper (`0x0b3604` candidate in `50.44`). |
| `0x0b9c44` | `256` | `0xad36c` | **REMOVED**: PR `#786` 200-tree 12-bit residual HR GBDT (`0x3efa1c3f` and prologue `1 → 0`). |
| `0x0b9a9c` | `240` | `0xace22` | **Modified** (`vfp=30`): small HR helper (`sim=0.3372`). |
| `0x0b6aa0` | `148` | `0xb9726` | **Shrunk** → `0x0bdd50` (`56 B`, `sim=0.4815`): small VFP (`16` ins) HR helper. |
| `0x0a9930` | `48` | `0xb6326` | Small non-FP helper stub (`vfp=0`). |
| `0x0ba3e0` | `32` | `0xa1e9c` | Small VFP helper stub (`vfp=3`). |

### 7.3 Shifted `50.44.1.0` `SIGPROC` Band (`VA 0x0a7000..0x0c6500`) Unmatched Functions

- **`60`** functions shifted into the `50.44.1.0` window from outside `50.41.1.0`'s `0x0a0000..0x0bf000` band (relocated).
- **`23`** unmatched functions partitioned cleanly:
  - **`11` non-physiological** `RRQ36031` WLC / `HLP` framing / OEM driver functions **excluded from physiological scope** (`0xa7002`, `0xa702c`, `0xa7414`, `0xa7458`, `0xa747a`, `0xa749e`, `0xa74c0`, `0xa7674`, `0xa7df8`, `0xa7f24`, `0xa8054`; all `vfp=0`, `n_flt=0`).
  - **`7` physiological refactor / V5 functions:** `0x0add0c` (`WEAR-DETECT V5`), `0x0be59c` (`160`-float HR extractor), `0x0bdebc` (HR helper), `0x0bee40` (HR helper), `0x0c0e08` (indexed `hr_rnn_feature_map`), `0x0bd614` (`156 B`, `vfp=7` HR helper), `0x0bdd50` (`56 B`, `vfp=5` HR helper).
  - **`5` small integer/stub helpers (`16..200 B`, `vfp=0`):** `0x0b3604` (`200 B`), `0x0b35b4` (`80 B`), `0x0b8c30` (`44 B`), `0x0b70f4` (`16 B`), `0x0c5694` (`16 B`).

### 7.4 Newly Identified Minor `CHANGED_BEHAVIOR` Item (`0x0b9f84` → `0x0bf29c`)

- `50.41.1.0` `0x0b9f84` (`1,040 B`, `vfp=113`, caller `0x0ba4be`) → `50.44.1.0` `0x0bf29c` (`1,120 B`, `vfp=130`, caller `0x0bf7de`, `sim=0.8000`).
- Retains exact `25 Hz` spectral/harmonic constants (`[0.0, 0.03162, 0.05623, 0.5, 6.283185, 12.566371, 18.849556, 25.0, 100.0]`), and **adds `vmov.f32 s29, #3.0` (`0x0bf516`) → `vmul.f32 s0, s16, s29` (`0x0bf552`)** (`3.0f` absent from `50.41` `0x0b9f84`). Status: **`PARTIALLY_UNDERSTOOD`** (exact physiological role of the `3×` multiplier not overclaimed).

### 7.5 Whole-Binary Physio-Keyword String Diff Check

- Across the entire binary (`50.41.1.0` → `50.44.1.0`), `52` physio-keyword strings were added and `3` removed. Excluding crypto/auth strings (`SECG_PRIME_*`, `load cert`), **every single added physiological string belongs to already-documented changes**: `Live Steps` (`WSBLE_CMD_SET_LIVE_STEPS`), `IMU APEX boost inhibit`, `VLED` (`3.5 V`), `red LED issue` / `ANALYTICS_FLAG_BAD_LED_SIG`, `ECG` raw default, `hr_rnn_feature_map entry out of range`, `WEAR-DETECT V5` (`skin_temp`/`hrc`), and the `3` config flags (`wear_detect_fast_event`, `spo2_group_add`, `spo2_group_remove`).

### 7.6 Final Nine-Domain Verdict & Confidence

| Domain | Change in `50.44.1.0` vs `50.41.1.0` | Confidence |
| --- | --- | --- |
| **1. HR measurement quality** | **Major refactor:** PR `#786` 200-tree residual GBDT removed; base features `397 → 160`; Model A (`sim=1.0000`) retrained; `0x0bf29c` adds `3.0×` scale (`PARTIALLY_UNDERSTOOD`); `PDAF` unchanged (`sim=0.9598`). | High (arch) / Low (clinical accuracy) |
| **2. RR / HRV provenance** | No change found; `R17` HeartKey `inner[23]` still `0x00`, `0xFFFF` sentinel unchanged. | High (binary) / Blocked (HeartKey units) |
| **3. Optical signal reliability** | `6-ch AGC` (`6,844 B`, `44/44` strings) & `SPO2` wrapper unchanged; new `VLED < 3.5 V` + `red LED` diagnostics + `spo2_group_add/remove`. | High |
| **4. Respiratory evidence** | Zero new strings, constants, or reachable modules found (`EXTERNALLY_BLOCKED`). | Medium (negative string/const check only) |
| **5. Sleep, wake & wear-state** | `SLEEPFLAG` (`sim=0.9441`) & `STRAP_FIT_DETECTOR` (`sim=0.9630`) unchanged; `WEAR-DETECT V5` adds `skin_temp`/`hrc` logging + `-40.0f → 0.001f` guard + `wear_detect_fast_event` (`id=46`). | High (binary) / Low (struct field `s18`) |
| **6. Sensor timing & sync** | No `R18` `subsecQ15` or timing-builder change observed; `Live Steps` adds timeout timer `0x13` & deferred packet replace. | Medium |
| **7. Activity, gait & motion** | `IMU APEX boost` adds `inhibit`/`pending` bytes; `WSBLE_CMD_SET_LIVE_STEPS` (`0x0743f8`) added as firmware counterpart to `WHOOP 5.84.0` `LiveStepsSessionGate`. | High |
| **8. Temperature measurement quality** | No thermistor driver/calibration change observed outside `WEAR-DETECT V5` `skin_temp` logging (`#0xaac`); `diag_nov28` confirms `-skinTemp` separates `HR==0` dropouts (`AUC 0.7239 / 0.9975`). | Medium |
| **9. Physiological telemetry availability** | `R16`, `R17`, `R18`, `R20`, `R21`, `R22`, `R26` string/builder layouts unchanged; `ECG` raw default enabled (`1`); internal QP signals NOT promoted to BLE opcodes. | High |

### 7.7 Exit Verdict

Locally actionable physiological differential analysis of **`50.44.1.0-bypass.bin` vs `maverick-50.41.1.0.bin`** is **exhausted**. Remaining gaps are strictly external (clinical ECG/PSG ground truth, paired `50.41.1.0`/`50.43.1.0` raw `R18` archives, live BLE wire captures for `Live Steps` / `VLED` / `red LED`, physical Red/IR mux identity, proprietary HeartKey units, and macOS `xcodebuild`/`XCTest` CI runners for Swift edits on `#793`, `#807`, `#810`).

---

## 8. Advanced Physiological R&D (`Targets 1–10`, Instruction-Exact & Local Validation)

> **Scope & Safety:** Continuation of PR `#809` covering all 10 remaining targets. Security/auth/bypass, proprietary weights, and HeartKey SDK internals remain strictly excluded. Zero raw personal timestamps, IDs, or records exported.

| Target | Finding | Evidence & Limitations |
| --- | --- | --- |
| **1. `WEAR-DETECT V5` `-40.0f` sentinel guard (`0x0adda0..0x0adde6`)** | **`CHANGED_IN_50_44` (exact branch semantics proved; `arg0+0x20` field name unproved)** | `0x0ae084` is the **sole** `-40.0f` (`0xc2200000`) float literal in the entire `1.57 MB` `50.44.1.0` binary (`0` in `50.41.1.0`, `0` `vmov.f32 #-40.0` in either image). V4 (`0x0a6604..0x0a6618`) checked `if arg0->0xb98 == 0.0f { s25 = 0.001f; }`; V5 replaces that with `if arg0->0x20 == -40.0f { s26 = 0.001f; }` (also storing `s26` at `0x100a6504` and gating `s26 > 0.5f` at `0x0ae57a` before computing `clamp((s26 / (arg0->0xba4 + 1)) / (arg0->0x149c + 0.25), 0, 1)`). `arg0` is `0x1009f3f8` (`+0x00` mode, `+0x08/+0x10` `u64` timestamps, `+0x18` counter, `+0x1c` wear/fit code); no direct writer to `0x1009f3f8+0x20` was found in `0x0a8e00..0x0aab00`, so we **do NOT claim** `arg0+0x20` is `skin_temp` without struct recovery. |
| **2. `0x0bf29c` `3.0f` multiplier (`0x0bf516..0x0bf552`)** | **`SOLVED` — synthetic test-mode waveform generator, NOT live HR** | `50.44.1.0` caller `0x0a95c8 → 0x0bf7b0` checks mode gate `0x0bf6fc` (`0x100d51c5 ∈ {1, 2}`), indexes a 3-entry `80 B` table (`0x00167a5c`: `250k` DC, `85/95`, `110/110`, `50/42` bpm, `4096 LSB/g` acc axis), and passes a 10-float descriptor to `0x0bf29c`. Where `50.41.1.0` (`0x0ba1da..0x0ba248`) called single-tone `0x0b9e84`, `50.44.1.0` inlines a **3-harmonic Fourier synthesizer** (`sin(ωt)`, `sin(2ωt)`, **`sin(3ωt)`** via `vmov.f32 s29, #3.0; vmul.f32 s0, s16, s29; bl 0x1050a4`) across 3 `int16[100]` channels at `100 Hz`. Not part of live HR estimation. |
| **3. HR model refactor vs quality** | **`CONFIRMED` (constants) / `EXTERNALLY_BLOCKED` (cross-fw accuracy)** | `SIGPROC-HR` main (`0x0ac6ec → 0x0b3efc`): **`10/10` float constants shared (`0` added, `0` removed)**. HR feature extractor (`0x0b768c → 0x0be59c`, `397 → 160` floats): dropped **only** `[-200.0, 0.2, 0.6, 0.7, 0.8, 0.9]` (`0` added), consistent with removing PR `#786`'s 200-tree residual HR GBDT (`0x0b9c44`). Cross-firmware accuracy comparison remains blocked (zero local `50.41.1.0`/`50.43.1.0` raw `R18` frames; zero ECG reference). |
| **4. High-VFP functions outside `SIGPROC`** | **`EXHAUSTED` (zero hidden physio modules found)** | All `69` `50.44.1.0` functions outside `0x0a7000..0x0c6500` with `≥12` VFP instructions classify cleanly: `32` `HeartKey` (`0x0e2000..0x0f7fff`, excluded), `17` `newlib/libm/dtoa` (`0x100000..0x108000`), `15` `pre_0xa7000` (`SENSORS` `0x997dc`, `SUPERVISOR` `0x542c4`, `LISTENER` `0xa5046`, `FUEL_GAUGE` `0x5dc10`, `itest_fuel_gauge_ao.c` `0x83d64`, `ICM45686` `0x66df4`/`0x669ec`, plus small scalers `0x84e54`, `0x84dbc`, `0x4f674`), and `5` `0xc65..0xe20` (`0xfee00` printf, `0xcb270`/`0xc9ba4` `atof`, `0xcfd7c` BLE GATT `0x2800`/`0x2801` lookup, `0xd8390` 12-bit packer). |
| **5. Structural respiratory screen** | **`NEGATIVE` (no hidden estimator found locally)** | All `18` `SIGPROC` functions combining breath-scale integer constants (`#0x12c..#0x9c4`) with `≥10` VFP instructions resolve to already-known pipelines (`WEAR-DETECT`, `0x0b4bb4`/`0x0bb5f8`/`0x0b6e58` 2048-pt FFT `0.73242`, `0x0b7104` `SLEEPFLAG` `30 s`, `0x0b3c48` IBI `[0.33333, 2.4]`, `0x0bf29c` test generator, `0x0be84e` HR extractor tail, `0x0ac1e0` AGC, `0x0b0db8` `SPO2`). Does not rule out cloud-only or neural paths. |
| **6. Timing, validity & cross-sensor consistency (`history.sqlite`, `2,503,129` rows)** | **`CONFIRMED` clean hygiene + `b5` explains `91.2%` of `HR`/`alt` divergence** | `hr0_with_nonempty_rr = 0/1,323` (`0.00%`); `rr_invalid_slot_mask_nonzero = 0`; `rr_padding_invalid = 0`; `rr_declared_len_mismatch_unmasked = 0`; `stuck_skin_runs (≥60 s) = 0`; `subsecQ15 != 0` on `98.65%` (`2,469,431/2,503,129`) and `100.0%` of `HR==0` (`1,323/1,323`); `HR==0` lacks `auxiliaryDiagnostics` on `758/1,323` (`57.3%`). **`|HR - heartRateAlt| ≥ 10 bpm`: `10,926/1,476,808` (`0.74%`), of which `9,965` (`91.20%`) occur with `b5 == 1`!** `hrQualityFlags` (`0..15`) is near-uniform (`151k–167k`/bin). |
| **7 & 8. Novel `psnrA`/`psnrB` & prospective `skinTemp` validation (`history.sqlite`)** | **`REPRODUCIBLE NEGATIVE` — keep `sq × b5` unchanged** | **Initial underfitted GD (`lr=0.4`, `0.05%` pos) produced a false-positive `+0.02332` for `psnrA/B` — retracted via exact Newton-Raphson IRLS excluding `-128` sentinel (`n_tr=175,020`, `n_ho=175,020`, `29` days):** `sq` `0.72569`, `sq+b5` **`0.74916`**, **`sq+b5+psnrA` `0.71076` (`−0.03841`, day-clustered 95% CI `[−0.05166, −0.01978]`)**; hurts across all 3 motion bands (`−0.0420` still, `−0.0378` light, `−0.5622` active `pos=1`) and reverse split (`−0.03413`, weight flips `−0.1422 → +0.1234`). `corr(psnrA, psnrB) = 0.9989`; `psnr == −128` is `0.58%` `≥10 bpm` vs `0.39%` valid (`1.49×`). **Prospective `HR==0` onset (`n_pos=22` isolated with full `[t−300..t]` vs `1,355` controls):** `cooling_60_300 = 0.5942`, `neg_skin_m30 = 0.5467` vs neg ctrl `|auxΔT| = 0.6056` (`sq_m60 = 0.6554`; low power `n_pos=22`). |
| **9. Unused production call sites on `origin/main` (`befe6d45`)** | **`AUDITED` (exact live count)** | **Active on `origin/main` (`DataQuality.swift`):** `signalQualityLogVariance` (`14` refs), `ibiIrregularBit0` (`5`), `strapFitState` (`5`), `PPGReliabilitySummary` (`3`). **Implemented in open PRs awaiting macOS CI queue:** `pdafHRSigmaBPM` (`#776`/`#786`), `spectralBurst` (`#784`/`#786`), `inner24Bit7` (`#790`), `HRVQualityProvenance` (`#793`), `AutoDetectionMode` (`#807`), `FirmwareProvenance` (`#810`). |
| **10. Motionless-awake (`ss=0`) vs steady sleep (`ss=2`), `mot ≤ 0.02 g` (`n=19,886` 1-min rows)** | **`CONFIRMED` cross-stream separation (NOT PSG clinical ground truth)** | Across **non-overlapping chronological halves** (`9,943` each): **`HR` `0.8950 / 0.8674`**, **`sq` `0.7858 / 0.7958`**, **`-skinTempC` `0.7779 / 0.7796` (`Δ < 0.002`!)**, `thermal_grad` `0.7091 / 0.6674`, `b5` `0.6251 / 0.6612`, `-psnrA` `0.5110 / 0.6549` (unstable). Confounding caveat: signed `aux1 - aux2` also shifts (`0.3083 / 0.3559`), consistent with daytime posture/ambient confounding, and `sleepState` is the band's own state label — **not independent PSG truth**. |

### Implementation Decision
- **No speculative production changes:** Protected algorithms (`docs/ALGORITHM_FREEZE.md`) and `DataQuality.swift`'s `sq × b5` model remain unchanged (`psnrA`/`psnrB` strictly hurt on IRLS holdout, prospective `skinTemp` cooling lacks power & doesn't beat control, and `0x0bf29c`'s `3.0f` belongs to a synthetic test generator).

### Exit Verdict (Exhausted)
All 10 targets in **Advanced Physiological R&D** for `50.44.1.0-bypass.bin` vs `maverick-50.41.1.0.bin` are now honestly resolved or explicitly bounded by external blockers (`arg0+0x20` full struct recovery, clinical ECG/PSG ground truth, paired `50.41.1.0`/`50.43.1.0` raw `R18` archives, live BLE wire captures for `Live Steps` / `VLED` / `red LED`, physical Red/IR mux identity, proprietary HeartKey units, and macOS CI runner queue).
