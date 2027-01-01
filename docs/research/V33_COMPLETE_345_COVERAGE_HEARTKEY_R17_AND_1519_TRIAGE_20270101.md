# V33 — Complete `345`-Fn `SIGPROC` Classification, `1,519` Unreachable Triage & `R17` HeartKey `inner[20..23]` Firmware Proof (`2027-01-01`)

> **Scope & Safety:** Authorized read-only clean-room audit of `maverick-50.41.1.0.bin` (`base 0x49000`). **Zero proprietary weights, SDK algorithms, security/auth internals, BLE/NFC internals, personal sensor rows, device IDs, or timestamps are exported.** Binary equivalence with `50.44.1.0` is NOT assumed. Protected algorithms (`docs/ALGORITHM_FREEZE.md`) are untouched.

## 1. P0 — Complete `345`-Function Canonical `SIGPROC` Classification (`126,512 B`)

All `345 / 345` (`100.0%`) canonical core `SIGPROC` functions and all `126,512 / 126,512 B` (`100.0%`) are now **classified by tier**, **without** inflating semantic understanding to `100%`:

| Tier | Functions | % of `345` | Code Bytes | % of `126,512 B` | Definition |
| --- | ---: | ---: | ---: | ---: | --- |
| `SEMANTIC_DOC_OR_TRIAGED` | `192` | `55.7%` | `105,996` | **`83.8%`** | Physiological functions semantically documented or instruction-triaged (V1–V32) |
| `PIPELINE_HELPER_TRIAGED` | `119` | `34.5%` | `10,278` | `8.1%` | Caller-linked helpers grouped under parent physiological pipelines (`77%` of remaining `152` are `<= 128 B`) |
| `NON_PHYSIOLOGICAL_TAG_READER` | `28` | `8.1%` | `8,512` | `6.7%` | Non-physiological tag-reader diagnostics compilation unit (`0x0bc9f0..0x0bf000`) |
| `NON_PHYSIOLOGICAL` | `2` | `0.6%` | `1,392` | `1.1%` | `0x0a0240` (`NFC COMMS` BPK SoC unwrap, `1,148 B`) + `0x0a0738` (`pack off`/`puffin` charger, `244 B`) |
| `DEAD_OR_UNUSED` | `4` | `1.2%` | `334` | `0.3%` | Zero BL callers and zero pointer references (incl. `0x0bc508` dual filter-bank init, `256 B`) |
| **TOTAL CLASSIFIED** | **`345`** | **`100.0%`** | **`126,512`** | **`100.0%`** | **Every canonical `SIGPROC` function classified; semantic understanding honestly reported at `192` (`83.8%` physio bytes)** |

Remaining `152` function size distribution: `<= 64 B`: `80`, `65..128 B`: `37`, `129..256 B`: `23`, `> 256 B`: `10` (largest physio helpers: `0x0aaafc` `524 B` → `0x0ab818`, `0x0a9e80` `340 B` → `0x0aaafc`, `0x0abd94` `280 B` → `0x0a92c8`, `0x0a9054` `264 B` → `0x0b6aa0`, `0x0aed14` `264 B` → `0x0af1dc`).

## 2. `GENUINELY_NEW` — `R17` HeartKey `inner[13..23]` Firmware Proof (Resolves `N-1` Offset/Sentinel & `N-3`)

Closest prior references: `STRAP_HRV_MAXIMUM_ACCURACY_AUDIT.md` (**N-1**, **N-3**), `docs/SENSOR_DECODING_5830_PHASE1.md`, `ios/Strap/Protocol/MGEcgPacket.swift`.

Previously, `origin/main` documented `heartKeyHRV` (`inner[21..22]`) and `heartKeyStressRaw` (`inner[23]`) as **unverified parser offsets** pending a live `R17` capture. Instruction-exact disassembly of `0x09883a` (`R17` serializer) and `0x0c35a0..0x0c37e4` (`ecg_control_ao.c`, calling the **HeartKey** SDK at `0x0e2000..0x0e9500`) establishes in `50.41.1.0`:

| `R17 inner[k]` | Wire `r4[8+k]` | Struct `[r4+off]` | Exact `50.41.1.0` Producer | Finding |
| --- | --- | --- | --- | --- |
| `inner[13]` | `r4[0x15]` | `[r5+0xd3]` (`u8`) | `sp[0x4c]` (`Qual %d`) | Matches `MGEcgPacket.swift` `qualityCode` |
| `inner[14]` | `r4[0x16]` | `[r5+0xd4]` (`u8`) | `0x0c3748..0x0c37de` (`bits 0..3`) | Matches `MGEcgPacket.swift` `stateBits` |
| `inner[15]` | `r4[0x17]` | `[r5+0xca]` (`u8`) | `sp[0x68]` (`Afib %d`) | Matches `MGEcgPacket.swift` `classifierCode` |
| `inner[16]` | `r4[0x18]` | `[r5+0xcb]` (`u8`) | `sp[0x64]` (`S2: %d`) | Matches `MGEcgPacket.swift` `classifierState` |
| `inner[17]` | `r4[0x19]` | `[r5+0xcc]` (`u8`) | `sp[0x60]` (`%%: %d`) | Matches `MGEcgPacket.swift` `progressRaw` |
| `inner[18]` | `r4[0x1a]` | `[r5+0xcd]` (`u8`) | `(sp[0x6f]<<3)\|(sp[0x6e]<<2)\|(sp[0x6d]<<1)\|sp[0x6c]` | Matches `MGEcgPacket.swift` `flagsRaw` |
| `inner[19]` | `r4[0x1b]` | `[r5+0xce]` (`u8`) | `sp[0x70]` (`HR %d`) | Matches `MGEcgPacket.swift` `hrRelatedRaw` |
| **`inner[20]`** | `r4[0x1c]` | `[r5+0xcf]` (`u8`) | `bl 0x0e25f4(0)` → `0x0e2c08` (`0x1011afe4`, default `0`) | **R17-only `u8` HeartKey getter** (`R16` skips it) |
| **`inner[21..22]`** | `r4[0x1d..0x1e]` | `[r5+0xd0..0xd1]` (`u16 LE`) | `bl 0x0e263c(0)` → `0x0e2d5c` (`0x1011afe6`, **sentinel `0xFFFF`** at `0x0e263e`) | **PINS `MGEcgPacket.swift` offset & `0xFFFF` sentinel (`N-1` layout gap resolved!)**; exact units/scale remain proprietary to HeartKey SDK |
| **`inner[23]`** | `r4[0x1f]` | `[r5+0xd2]` (`u8`) | **`0x0c3732: movs r1, #0; 0x0c3740: strb.w r1, [r4, #0xd2]`** | **PROVES `N-3` — `heartKeyStressRaw` is HARDCODED `0x00` in `50.41.1.0`!** Zero other `#0xd2` writes in `0x0c3000..0x0c3900` |

## 3. P3 & P4 — `1,519` Non-`SIGPROC`-Reachable Functions Triage

| Subsystem Category | Functions | % of `1,519` | Bytes | Notes |
| --- | ---: | ---: | ---: | --- |
| `UNCLASSIFIED_TINY_LE_64B` | `758` | `49.9%` | `22,968` | Tiny leaf/stub/thunk helpers without strings |
| `UNCLASSIFIED_GT_64B` | `478` | `31.5%` | `96,940` | Includes bulk of **proprietary HeartKey ECG SDK (`0x0e2000..0x0e9500`, `26` callers from `ecg_control_ao.c`)** + C/math helpers |
| `BLE_RADIO_EXCLUDED` | `110` | `7.2%` | `155,306` | Excluded (comms) |
| `SENSOR_OPTICAL_WEAR` | `38` | `2.5%` | `20,440` | `MAX86176`, `DRV2625`, `SUPERVISOR`, `FUEL_GAUGE`, flash logging |
| `STORAGE_LOGGING_INFRA` | `33` | `2.2%` | `9,178` | `Flog` / `nand_diag` |
| `SENSOR_IMU_MOTION` | `28` | `1.8%` | `11,640` | `ICM45686` / `ICM45686_EDMP` step threshold, ODRs, FIFO (`ALREADY_KNOWN` hardware) |
| `POWER_CHARGER_PMIC` | `15` | `1.0%` | `3,424` | `LC709205F` / PMIC |
| `MATH_OR_DSP_NO_STR` | `14` | `0.9%` | `8,380` | **Includes HeartKey ECG/AFib DSP (`0x0e579c`, `0x0e78cc`, `0x0e8eac`, `0x0e73ac`, `0x0e7134`, `0x0e3144`)** + libm trig |
| `RTOS_KERNEL_INFRA` | `11` | `0.7%` | `4,112` | QP/RTOS |
| `SENSOR_ECG` | `10` | `0.7%` | `7,156` | `ecg_control_ao.c` (`0x0c35a0`), `MAX86176` leads-on, `R16` (`0x0989c8`) |
| `SECURITY_AUTH_EXCLUDED` | `8` | `0.5%` | `84,152` | Excluded (security) |
| `SENSOR_TEMP` | `5` | `0.3%` | `6,816` | `LC709205F` SoC/temp + `0x061f48` (`ALREADY_KNOWN` skin NTC) |
| `HAL_PERIPHERAL_DRIVER` | `4` | `0.3%` | `844` | Bus init |
| `DFU_BOOT_INFRA` | `3` | `0.2%` | `1,040` | Update image |
| `PHYSIO_METRIC_CANDIDATE` | `2` | `0.1%` | `1,916` | Duty-cycle stats / IOM power (not physiological estimators) |
| `UI_HAPTIC_LED` | `2` | `0.1%` | `556` | UI |

**Key P4 conclusion:** The single largest previously unmapped physiological subsystem outside the `SIGPROC` call graph is the proprietary **`HeartKey` ECG/AFib SDK (`0x0e2000..0x0e9500`, `26` external callers from `ecg_control_ao.c`)**. Zero hidden respiratory, sleep-staging, or HRV algorithms were found outside `SIGPROC` and `HeartKey`.

## 4. P5 — STRAP Utilization & Next Steps
- **Actionable doc/contract update confirmed:** `MGEcgPacket.swift` already reads `inner[21..22]` (`u16 LE`, `0xFFFF` sentinel) — **layout & sentinel are now firmware-verified on `50.41.1.0` (`N-1` offset/sentinel closed; units/scale still open)**; `heartKeyStressRaw` (`inner[23]`) is proven **hardcoded `0x00` in `50.41.1.0`** (`N-3` closed — do NOT display as stress).
- **Protected algorithms:** Unchanged. No speculative Swift changes pushed without Mac `xcodebuild`/`XCTest`.
- **Remaining external blockers:** `50.43.1.0`/`50.44.1.0` firmware binaries, HeartKey `0x0e2d94` scale/units confirmation + live R17 capture, clinical ECG/PSG ground truth, physical Red/IR LED slot mux (`MEAS2_LEDB == MEAS3_LEDB == 0x6a`), and macOS `xcodebuild`/`XCTest` CI runners.
