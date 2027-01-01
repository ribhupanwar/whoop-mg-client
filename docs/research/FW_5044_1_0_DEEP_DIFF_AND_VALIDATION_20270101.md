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
| **A. Heart Rate** | `261.5 KB` HR model overhaul (`PDAF..EDMP`) | **`GENUINELY_NEW`** | `50.41` had `374.5 KB` (`0x10b200..0x127000` `114.2 KB` w/ `18,596` `0xFFFF` entries + `0x127000..0x14b000` `147.5 KB` + `0x14b000..0x166900` `112.9 KB`). `50.44` removes the first `261.6 KB` (`34/4,019` `64 B` blocks remain anywhere; `int 397` drops `1 → 0`), leaving only `113.0 KB` (`0x11eb80..0x13a500`, `H≈7.45`, `f32(|v|<10)=14.6%`, `0` `0xFFFF`, `1/1,754` `64 B` blocks shared = retrained weights). |
| **A. Heart Rate** | `hr_rnn_feature_map` (`170`-feature RNN pipeline) | **`GENUINELY_NEW`** | `50.44` adds `hr_rnn_feature_map entry out of range` (`VA 0x167b56`), code at `0x0c0e08` (called by `0x0b4720`; `16 B` signature absent in `50.41`). Maps `160` base floats (`0x280 B`) + `10` extra floats (`160..169` via `tbb`) → `170`-float vector (`0x2a8 B`) with NaN check (`vcmp.f32 s15, s15`), feeds `175`-float buffer (`0x2bc B`) and inference call `0x0bfee8`. **No weights or feature-index tables exported.** |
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
| **F. Wear / Temp / ECG** | `SIGPROC-WEAR-DETECT V5` debug log (`skin_temp`, `hrc`) | **`CHANGED_IN_50_44`** | Appends `, skin_temp = %f, hrc = %d` (`VA 0x1347a4`, ref `0x0aeb80`). **`#0xaac` (`skin_temp`) appears strictly twice (`0x0aea84`, `0x0aeb04`), both in log formatting — logging-only addition, NOT proved to alter state transitions.** |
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

## 4. Real-Data Validation (`Phase 5` — `diag_nov28` Non-Overlapping Chronological Halves)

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

## 5. Implementation Decision (`Phase 6`) & Remaining Blockers

- **No speculative production code changes:** None of `50.44.1.0`'s internal QP signals (`0x86`, `0x21`, `0x17`) are promoted to BLE wire command opcodes or `BandHardwareEvent` wire enums without live wire captures confirming packet framing. `R16–R26` formats remain compatible with `origin/main` decoders.
- **No protected algorithm changes:** `docs/ALGORITHM_FREEZE.md` is respected (`hr_rnn` weights/tables not extracted; `PDAF`/`SLEEPFLAG`/`STRAP_FIT_DETECTOR` unchanged).
- **Remaining externally blocked questions:**
  1. Live BLE wire capture confirming `WSBLE_CMD_SET_LIVE_STEPS` opcode ID, `red LED` (`0x86`) / `VLED` (`0x17, 5`) framed event IDs (if emitted over BLE at all).
  2. Physical Red/IR LED slot mux identity (`MEAS2_LEDB == MEAS3_LEDB == 0x6a`).
  3. Proprietary HeartKey `R17 inner[21..22]` units/scale.
  4. Clinical ECG/PSG ground truth & independent `50.44.1.0` vs `50.41.1.0` HR accuracy comparison on paired reference data.
