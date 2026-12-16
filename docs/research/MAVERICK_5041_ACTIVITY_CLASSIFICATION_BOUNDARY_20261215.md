# WHOOP Maverick 50.41.1.0 Firmware General Sport Classification & Inference Boundary Analysis

- **Date**: 2026-12-15
- **Research Branch**: `research/maverick-5041-activity-classification-20261215`
- **Primary Reference Binary**: `maverick-50.41.1.0.bin`
  - **Expanded Size**: `1,734,960` bytes
  - **Expanded SHA-256**: `74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80`
  - **Compressed `.zbin` Size**: `1,152,584` bytes (`maverick-50.41.1.0.zbin`)
  - **Compressed `.zbin` SHA-256**: `1eddf82b2f97d28cad36baf494eae250130e2bd0fe54a538fca68593f8ff0c04`
- **Ghidra Project & Mapping**: `Maverick_50_41_Base49000_20261213-182243-639179` (`ARM:LE:32:Cortex`, static flash rebase `0x49000`; `rebased_addr = file_offset + 0x49000`), opened strictly `-readOnly -noanalysis`.
- **Reproducible Verification Tool**: [maverick_5041_activity_audit.py](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/maverick-5041-activity/tools/research/maverick_5041_activity_audit.py) and [test_maverick_5041_activity_audit.py](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/maverick-5041-activity/tests/test_maverick_5041_activity_audit.py).
- **Phase 3 Validation, Physical Cross-Validation & STRAP Matrix**: See [MAVERICK_5041_PHASE3_VALIDATION_AND_INTEGRATION_20261215.md](MAVERICK_5041_PHASE3_VALIDATION_AND_INTEGRATION_20261215.md) and [strap_firmware_utilization_matrix.json](strap_firmware_utilization_matrix.json).

---

## 1. Executive Conclusion & Firmware-to-Client Boundary

Static read-only reverse engineering of the complete rebased `maverick-50.41.1.0.bin` firmware establishes that **the wearable firmware contains no general multi-sport classifier**. No firmware routine assigns or emits WHOOP's 45+ general sport IDs (e.g., Walking, Running, Cycling, Elliptical, Rowing, Swimming, Weightlifting), automatic workout start/end boundaries, or per-sport classification probabilities.

Instead, every on-band DSP pipeline, finite-state machine, decision-tree ensemble, and neural network in `50.41.1.0` serves a distinct non-sport role and exports raw or intermediate telemetry over a **closed 7-revision sensor packet surface** (`R16, R17, R18, R20, R21, R22, R26`):

```mermaid
flowchart LR
    ICM["ICM-45686 IMU (100 Hz Accel/Gyro + EDMP)"] -->|IREG 0x9c..0xa0| STEP["000c2b0c -> 0006559c -> 00097c24"]
    ICM -->|100 Hz 3-axis int16 x2| R21["R21 Serializer 00098694 (Type 43 raw 6-axis IMU)"]
    PPG["Optical PPG + 3-Axis Accel FFT"] -->|000b4074 -> 000ab8e0 -> 000a9314| DSP["Motion Spectral & HR Pipeline"]
    DSP -->|Harmonic Fundamental +0xa4 -> 0x300| A1DD8["000a1dd8"]
    PPG -->|1024-pt RFFT 000ae404| FIT["STRAP_FIT_DETECTOR 000af1dc + XGBoost 000af7e0 (0..3)"]
    PPG -->|29-tree quality 000aeaec| QUAL["000ad668 Quality Byte"]
    DSP -->|NN features| LSTM["HR Conv/LSTM 000babc8 (Scalar HR float)"]
    DSP -->|000afbbc| SLEEP["SLEEPFLAG FSM (WAKE/STILL/SLEEP/UP)"]
    STEP -->|step, cadence, gait <3 else 0xff| R18["R18 00098294 + R22 v4 000b19c8"]
    A1DD8 -->|inner[97] spectral byte| R18
    FIT --> R18
    QUAL --> R18
    SLEEP -->|bits 29..30| R18
    R18 -->|BLE Sync| BOUNDARY["Phone / Cloud General Sport & Strength Inference"]
    R21 -->|BLE Sync / Real-Time| BOUNDARY
```

This directly resolves two open gates from prior research ([ACTIVITY_GENERAL_SPORT_PRODUCER_TRACE_20261214.md](https://github.com/ribhupanwar/whoop-mg-client/pull/640) and [IPA_583_WAD_SAVE_SENSOR_REVISION_REQUIREMENTS_20261215.md](https://github.com/ribhupanwar/whoop-mg-client/pull/641)):
1. **Why prior base-zero Ghidra queries missed `0x47482` and `0x58dd8`**: those file offsets map to rebased addresses `0x090482` (inside `FUN_00090644` at `0x090644`) and `0x0a1dd8` (`FUN_000a1dd8`), which are now completely decompiled and traced.
2. **Packet revision coverage on Maverick `50.41.1.0`**: Common packet header builder `FUN_00098bfc` (`0x04fbfc`) has **exactly 7 callers** across the entire binary (`R16, R17, R18, R20, R21, R22, R26`). Revisions `R9, R12, R19, R24, R25, R28` have zero writers in `50.41.1.0.bin`.

---

## 2. Outbound Sensor Packet Builder Census (`0x04fbfc` / `0x00098bfc`)

### Metadata
- **Firmware**: `50.41.1.0`, SHA-256 `74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80`
- **File Offset -> Rebased VA**: `0x04fbfc` -> `0x00098bfc` (plus dispatch/wrappers `0x04fc48..0x050308` -> `0x00098c48..0x00099308`)
- **Verification**: Exhaustive scan of all 32-bit Thumb-2 `BL` instructions in `maverick-50.41.1.0.bin` (`tools/research/maverick_5041_activity_audit.py`) returns **exactly 7 callers**.

| Revision | `param_2[9]` | Wrapper File Off / VA | `BL 0x098bfc` File Off / VA | Serializer File Off / VA | Primary Payload / Role |
|---|---:|---|---|---|---|
| **R16** | `0x10` (16) | `0x0501ec` / `0x000991ec` | `0x050208` / `0x00099208` | `0x04f9c8` / `0x000989c8` | Multi-channel PPG / optical frame (`0x630` len) |
| **R17** | `0x11` (17) | `0x050308` / `0x00099308` | `0x050322` / `0x00099322` | `0x04f83a` / `0x0009883a` | Compact 200-byte sample telemetry (`0xf0` len) |
| **R18** | `0x12` (18) | `0x04fc48` / `0x00098c48` | `0x04fc62` / `0x00098c62` | `0x04f294` / `0x00098294` | Processed biometrics, HR/SpO2/skin-temp, `SLEEPFLAG`, HW step/gait, `inner[97]` |
| **R20** | `0x14` (20) | `0x04fd60` / `0x00098d60` | `0x04fd7c` / `0x00098d7c` | `0x04f56c` / `0x0009856c` | Optical/multi-channel time series (`0x85c` len) |
| **R21** | `0x15` (21) | `0x04fe80` / `0x00098e80` | `0x04fe9c` / `0x00098e9c` | `0x04f694` / `0x00098694` | Raw 100 Hz 3-axis Accel + 3-axis Gyro (`0x4d4` payload) |
| **R22** | `0x16` (22) | `0x04ffa0` / `0x00098fa0` | `0x04ffbc` / `0x00098fbc` | `0x04f7e0` / `0x000987e0` | Compressed R-R IBIs, motion counters (`0x84..0x85`), step tag4 (`0xbc` len) |
| **R26** | `0x1a` (26) | `0x0500cc` / `0x000990cc` | `0x0500e2` / `0x000990e2` | `0x04f79e` / `0x0009879e` | 72-byte PIP/pulse summary (`0x58` len) |

- **Resolved Negative Leads**:
  - `R9, R12, R19, R24, R25, R28` are referenced in mobile iOS metadata ([IPA_583_WAD_SAVE_SENSOR_REVISION_REQUIREMENTS_20261215.md](https://github.com/ribhupanwar/whoop-mg-client/pull/641)), likely for cross-generation hardware compatibility (e.g., WHOOP 4.0) or alternate firmware builds, but have **no writer calling `0x098bfc`** in `maverick-50.41.1.0.bin`.
  - Prior R19 lead at `0x08fcc4` (`0x000d8c78`) is confirmed as SPI NAND flash read issuing opcode `0x13` (page read to cache) and `0x6b` (quad output fast read), not a sensor packet serializer.

---

## 3. Detailed Firmware Component Evidence

### 3.1 Hardware Pedometer & 3-Class Gait Pipeline (`ICM-45686` -> `R18[49..55]` / `R22 v4`)

- **Firmware**: `50.41.1.0`, SHA-256 `74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80`
- **File Offsets & Mapped VAs**:
  - `0x079b0c` (`0x000c2b0c`): EDMP step-count IREG reader (`0x9d`, `0x9c`)
  - `0x01c59c` (`0x0006559c`): EDMP step/cadence/gait poller
  - `0x04ec24` (`0x00097c24`): periodic collector storing into context `+0x4be..0x4c1` -> `param_6+0x1a12..0x1a15`
  - `0x04f294` (`0x00098294`): `R18` serializer (`frame[0x39..0x3f]`, i.e., `inner[49..55]`)
  - `0x0689c8` (`0x000b19c8`): `R22` version 4 writer (`frame[0x92]` / `frame[0x7e]` / `frame[0x96]`)
- **Decompiled Excerpt (`000c2b0c`, `0006559c`, `00098294`)**:
```c
// 000c2b0c @ 0x079b0c
void FUN_000c2b0c(undefined2 *param_1, ushort param_2, undefined4 param_3) {
  iVar1 = thunk_FUN_000651ee(0x9d, (int)&uStack_c + 2, param_3, 0, param_1);
  if ((iVar1 == 0) && (iVar1 = thunk_FUN_000651ee(0x9c, (int)&uStack_c + 3), iVar1 == 0)) {
    *param_1 = CONCAT11(uStack_c._2_1_, uStack_c._3_1_);
  }
}

// 0006559c @ 0x01c59c (reads step match up to 6 tries, then cadence + gait class)
iVar1 = FUN_000c2b44((int)&uStack_18 + 2); // IREG 0x9f (cadence)
if ((iVar1 == 0) && (iVar1 = FUN_000c2b4c((int)&uStack_18 + 3), iVar1 == 0)) { // IREG 0xa0
  *param_1 = local_14._2_2_;
  *(undefined1 *)(param_1 + 1) = uStack_18._2_1_;
  *(undefined1 *)((int)param_1 + 3) = uStack_18._3_1_;
}

// 00098294 @ 0x04f294 (R18 packet serializer, inner[55] = param_2[0x3f])
bVar2 = *(byte *)(param_6 + 0x1a15);
if (bVar2 < 3) {
  param_2[0x3f] = bVar2;
} else {
  // logs "%6llu: %s: Invalid step activity classification: %u\n" @ 0x11bd9c
  param_2[0x3f] = 0xff;
}
```
- **Callers & Callees**:
  - `00094ba0` -> `00097c24` -> `0006559c` -> `000c2b0c` / `000c2b44` / `000c2b4c`.
  - `00098c48` -> `00098294` (reads `param_6 + 0x1a12..0x1a15`).
  - `000a1dd8` -> `000b1bec` / `000b19c8` (copies `param_1 + 0x1a12` and `param_1 + 0x1a16`).
- **Input Features**: On-chip ICM-45686 EDMP pedometer registers `0x9c..0xa0`.
- **Output Data Format**:
  - `R18 frame[0x39..0x3a]` (`inner[49..50]`): step count (swapped against software override `param_5+0x456` when `param_5[0x454] != 0`, which sets flag `0x10` in `param_2[0x40]`).
  - `R18 frame[0x3b..0x3c]` (`inner[51..52]`): `uint16` zero-extended cadence byte (`*(byte*)(param_6 + 0x1a14)`).
  - `R18 frame[0x3f]` (`inner[55]`): step activity class in `{0, 1, 2}` (unknown/walk/run) with `0xff` error sentinel.
- **Output Consumer**: BLE Revision 18 and Revision 22 tag4 stream -> phone/cloud sync.
- **Classification Mapping & Limitations**: Hardware 3-state gait/step detector only (`< 3` or `0xff`). Does **not** produce multi-sport IDs (Cycling, Rowing, Swimming, Weightlifting, etc.).
- **Confidence**: High (directly verified register reads, poller, validator, string literal, and serializers).

---

### 3.2 Motion Spectral & Harmonic Pipeline (`000b4074` -> `000ab8e0` -> `R18[97]` & `R22 v2`)

- **Firmware**: `50.41.1.0`, SHA-256 `74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80`
- **File Offsets & Mapped VAs**:
  - `0x06b074` (`0x000b4074`): harmonic motion fundamental extractor (`1,924` decompiled lines)
  - `0x0628e0` (`0x000ab8e0`): motion cancellation & spectral wrapper (caller `0x000ac324`)
  - `0x060314` (`0x000a9314`): sigproc epoch aggregator (caller `0x000a1690`)
  - `0x058690` (`0x000a1690`): sigproc output builder (`param_4 + 0x25c..0x314`)
  - `0x058dd8` (`0x000a1dd8`): epoch orchestrator (caller `0x00090644` `0x47644`, including `0x090482` / file `0x47482`)
- **Decompiled Flow**:
```c
// 000b4074 @ 0x06b074 -> 0xb8-byte motion summary struct
fVar40 = (iVar9 == 0) ? DAT_000b5ddc : (fVar44 / (float)VectorSignedToFloat(iVar9, ...)); // 0.0f fallback
// Builds up to 20 harmonics (local_170[0..19] <= DAT_000b5dd0 = 573.0f BPM)
local_80  = VectorFloatToUnsigned(fVar35 + 0.5, 3); // +0xa0
uStack_7c = VectorFloatToUnsigned(fVar40 + 0.5, 3); // +0xa4 -> R18 inner[97] & R22[0x85]
local_78  = uVar33;                                 // +0xa8 (harmonic count)
uStack_74 = (uint)bVar30;                           // +0xac (flag)
local_70  = *(uint *)(iVar20 + 0x284);              // +0xb0 -> R22 v2[0x84] (shifted)
uStack_6c = *(uint *)(iVar20 + 0x288);              // +0xb4

// 000ab8e0 -> copies 0xb8 struct to param_6; runs adaptive LMS/notch filter 000a9cdc if +0xa8 != 0
// 000a9314 -> copies 0xb8 struct to param_2 + 0xa48
// 000a1690 -> copies 0xb8 struct from 0x1009b368 to param_4 + 0x25c..0x314 (so +0xa4 -> param_4 + 0x300)
// 000a1dd8 -> uVar12 = FUN_000a8b24(*(uint *)(param_2 + 0x300)); *(byte *)(param_2 + 0x448) = uVar12;
// 00098294 -> param_2[0x69] = param_5[0x448];  // R18 inner[97]
// 000b187c -> param_3[0x85] (clamped *(uint*)(r1+0x304) to 255), param_3[0x84] (*(uint*)(r1+0x2fc) to 255)
```
- **Input Features**: Multi-axis accelerometer spectral arrays + PPG channel 1 spectrum passed via `000ac324`.
- **Output Data Format**: `0xb8`-byte descriptor containing up to 20 harmonic frequencies (up to `573.0` BPM), primary/fundamental rounded unsigned frequencies (`+0xa0`, `+0xa4`), harmonic count (`+0xa8`), validity byte (`+0xac`), and persistence counters (`+0xb0`, `+0xb4`). Saturated to `0..255` in `R18 inner[97]` (`frame[0x69]`) and `R22 v2[0x84..0x85]`.
- **Output Consumer**:
  1. Adaptive PPG motion cancellation (`000a9cdc` using `arm_cos_f32` `0x0ed254` & `arm_sin_f32` `0x0ed2e4`).
  2. Internal HR estimation routines (`000b6b34`, `000b6d0c`, `000babc8`) called by `000ac6ec`.
  3. Telemetry export via `R18 inner[97]` and `R22 v2[0x84..0x85]`.
- **Classification Mapping & Limitations**: Produces periodic motion-frequency estimates (used to reject motion cadence aliasing from optical HR) rather than discrete sports. Note: `000b4074` lines 1609-1639 check axis motion frequencies against `1.666` (`DAT_000b5ab0`) and `0.6` (`DAT_000b5ab4`), and smooth fundamental estimates via `000b2b2c`/`000b2ba4`.
- **Confidence**: High (full caller/callee chain traced from `000b4074` through `00090644` and `00098294`/`000b187c`).

---

### 3.3 On-Band ML Classifiers & Neural Networks Are Non-Sport Models

Every trained statistical model or neural network present in `maverick-50.41.1.0.bin` was located, decompiled, and tied to its consumer:

1. **`STRAP_FIT_DETECTOR` XGBoost Tree Ensemble (`000af1dc` @ `0x0661dc` -> `000af7e0` @ `0x0667e0`)**:
   - **Callers**: Called unconditionally by `000a1690` (`0x058690`) line 246 (`if (*pcVar9 != '\0' && pcVar9[4] != '\0')`).
   - **DSP & Input Features**: Invokes `FUN_000ae404` (`0x065404`) 3 times on 250-sample (`0xfa`) buffers zero-padded to 1024 points (`0x400`) via CMSIS-DSP `arm_rfft_fast_f32` (`0x0edbb4`) and `arm_cmplx_mag_f32` (`0x0ed0ec`). Computes power ratios over 1-5 Hz and 5-12 Hz around motion harmonics plus statistical features (`FUN_000a8d98`, `000a8e38`, `000a8ef4`, `000a8c0c`), standardized over `18` (`0x12`) features: `(*pfVar12 - mean) / std`.
   - **Model & Output**: `FUN_000af7e0` walks fixed-point trees (`node == 0xff` leaf sentinel, guard string `"REACHED INVALID XGB FD QUAL MODEL NODE"` at `0x108d7c` / `0x151d7c`), accumulates leaf score, applies logistic sigmoid `1.0 / (exp(-score) + 1.0)`, thresholds probability into binary prediction, and smooths a 60-second (`0x3c`) history buffer via `000a8d34`/`000a8530` into discrete strap-fit state `0..3` (`param_4[0x209]`, ORing `0x800` status bit into `param_4+4` when state `== 2`).
   - **Role**: Determines strap fit tightness/contact quality, **not** general sport type.

2. **Optical Signal-Quality 29-Tree Classifier (`000aeaec` @ `0x065aec` inside `000ad668` @ `0x064668`)**:
   - **Caller**: `000ac6ec` -> `000ad668`.
   - **Output**: Feeds `R18` byte `param_2[0x20]` (`inner[32]`, copied via `param_2 + 0x20` / `result+0xa41` from optical HR pipeline).
   - **Role**: PPG signal-quality classification, **not** sport classification.

3. **Heart-Rate Conv1D + RNN/LSTM Neural Network (`000babc8` @ `0x072bc8`)**:
   - **Caller**: `000ac6ec` (`0x0636ec`).
   - **Callees**: `000ba9f8` (dense/recurrent linear blocks), `000baa90` (LayerNorm), `000f4f40` (`expf` for sigmoid `1/(1+exp(-x))`), `000f4e88` (`tanhf`).
   - **Architecture & Output**: Standardizes input vector (`(x - mean)/std`), runs recurrent layers (`param_1+0x10`), 1D convolutions (`param_1+0x48` with `0x2c`-byte layer descriptors), LSTM gate updates, LayerNorm, residual projection (`param_1+0x24`), and writes scalar float `*param_4` (checked against `DAT_000baf28`) back to `000ac6ec` HR estimation.
   - **Role**: Neural heart-rate estimator, **not** multi-class sport classifier.

4. **`SLEEPFLAG` 4-State Motion/Sleep FSM (`000afbbc` @ `0x066bbc`)**:
   - **Caller**: `000a1690` (`0x058690`) line 223 (`FUN_000afbbc(uVar18, param_4 + 4)`).
   - **Output & Strings**: Sets bits 29..30 of `output+4` (`R18 frame[0x20..0x23]` -> `inner[27]` bits 5..6). Exact diagnostic strings (`0x10ad1f..0x10af99` / `0x153d1f..0x153f99`) prove the 4 states are `0=WAKE, 1=STILL, 2=SLEEP, 3=UP`, reproducing prior PR #641 findings with full rebased decompilation.

---

### 3.4 Raw 6-Axis IMU Streaming (`R21` `00098694`) & Physical MG `50.44.1.0` Evidence

- **Firmware**: `50.41.1.0`, SHA-256 `74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80` (`0x04f694` -> `0x00098694`, wrapper `0x00098e80`)
- **Decompiled Format**:
  - `param_2[9] = 0x15` (`R21`), total size `0x4dc` (`param_2[2..3] = {0xd4, 0x04}`, header `0xaa 0x01 ...`, CRC32-trailer at end).
  - Accelerometer block at `frame+0x16`: ODR `100` Hz, sample count byte `*(param_5 + 0x1555)`, range/scale `3`, `3` axes x `200` bytes (`frame+0x1c`, `+0xe4`, `+0x1ac`).
  - Gyroscope block at `frame+0x274`: ODR `100` Hz, sample count byte `*(param_5 + 0x1556)`, range/scale `5`, `3` axes x `200` bytes (`frame+0x280`, `+0x348`, `+0x410`).
- **Physical MG Verification (`mg-activity-motion-20261215-153303.log`)**:
  - Device: MG (`hardware: WS50_r00`, `firmware: 50.44.1.0`, `sigproc_version: 12.0.6`).
  - Observed frames: **12 CRC-valid Type-43 (`0x2b`) revision 21 records** (`1,198` accelerometer + `1,198` gyroscope 3-axis sample rows at `100 Hz` ODR; 10 complete consecutive 1-second blocks of 100 samples + 2 startup 99-sample blocks) plus **4 `EVENT_124` (`0x30`) control-change events** (`seq 248..251`).
  - Zero Type 51/52/40 frames and zero general sport IDs or workout labels were emitted.
  - **Cross-Version Caveat**: No `50.44.1.0` binary exists on local disk (`C:\STRAP-MCP\firmware` holds only `50.41.1.0`). Therefore byte-for-byte parity between `50.41.1.0` and `50.44.1.0` beyond observed `R21` layout and `EVENT_124` emission is unverified.

---

### 3.5 Previously Unresolved Seeds, CLI Mock Mode & PCONF Feature Flags

- **`EVENT_124` (`0009404c` @ `0x04b04c`)**: Called from `00094ba0` and `00095fc4`. Logs `"IMU sensor collection src changed to: %d. Backlog: %.1f\n"` (`0x0d17e7` / `0x11a7e7`) and `"ignored"` variant (`0x0d175a`). Controls raw IMU buffering/collection mode, not activity classification.
- **`"EXERCISE"` (`0x0d5d4b` / `0x11ed4b`)**: Referenced only in BIST/mock CLI handler `000a342c` (`0x05a42c`, caller `00053660`) alongside `"SLEEP"` and `"DAILY"` test selectors. Not part of production automatic detection.
- **`0x083120` in `000825c4` (`0x3a2f4` CLI debug seed)**: CLI test/diagnostic command invoking `thunk_FUN_00064f3c` -> `0006559c` to read ICM-45686 EDMP step registers on demand.
- **Static PCONF / A-B Table (`0x166fc0` -> `0x001affc0`)**:
  - Contains strings `enable_pdaf_walk_det` (`0x1672e0` / `0x001b02e0`, default `0`), `enable_maverick_model` (`0x167308` / `0x001b0308`, default `0`), and `enable_passive_strap_fit_gen5` (`0x167380` / `0x001b0380`, default `1`).
  - Exhaustive audit of PCONF accessors (`0x0c3a5c`, `0x0c3ab0`, `0x0c3c28`) and A/B flag readers (`0x0b1580` / `0x0b170e`, `0x097dfc`) shows **zero active callers** indexing IDs `0xc` (`12`), `0xd` (`13`), or `0x10` (`16`) in `maverick-50.41.1.0.bin`. `enable_pdaf_walk_det` and `enable_maverick_model` exist purely as stubbed/default-off configuration rows in this image.

---

## 4. Boundary Summary & Remaining Limitations

1. **Confirmed Architecture Boundary**: On Maverick `50.41.1.0`, the wearable executes optical/IMU acquisition (`R21`), hardware pedometer/3-class gait (`R18[49..55]`), adaptive motion cancellation & spectral features (`000b4074` -> `R18[97]` / `R22`), strap-fit XGBoost (`000af1dc`), optical signal quality (`000aeaec`), HR LSTM (`000babc8`), and `SLEEPFLAG` (`000afbbc`). It does **not** run automatic 45-sport classification (`sportId`) or workout boundary segmentation on-band; those execute downstream on phone/cloud using synced sensor revisions.
2. **Unresolved Limitations**:
   - Installed MG `50.44.1.0` firmware image is unavailable locally, so changes introduced between `50.41.1.0` and `50.44.1.0` (if any) cannot be statically audited.
   - `enable_maverick_model` and `enable_pdaf_walk_det` in PCONF have no active code paths in `50.41.1.0`, leaving open whether a future or alternate Maverick build enables an on-band model behind those flags.
   - Downstream iOS (`WHOOP 5.83.0`) and server-side sport classifier weights/thresholds remain outside the wearable binary scope.
   - **Phase 2 Expansion**: Exact `R18`/`R21`/`R22`/`R26` motion formulas (`dynamic_accel_g = maxAdjacentMagnitudeDelta`, `gravity_g`, `inner[97]` vs `inner[98..101]`, byte-32 disambiguation, `0x000b2574` orientation/flatness), all `51->32->32->1` / `45->15->10->10->1` / `29-tree` model traces, indirect `BLX Rm` audit disclosures, STRAP utilization matrix, and PR `#640` handoff schema are documented in [MAVERICK_5041_PHASE2_MOTION_CONTRACTS_AND_UTILIZATION_20261215.md](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/maverick-5041-activity/docs/research/MAVERICK_5041_PHASE2_MOTION_CONTRACTS_AND_UTILIZATION_20261215.md) and [maverick_5041_motion_feature_contract.json](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/maverick-5041-activity/docs/research/maverick_5041_motion_feature_contract.json).
