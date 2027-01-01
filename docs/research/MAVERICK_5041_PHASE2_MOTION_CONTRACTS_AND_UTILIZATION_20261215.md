# Maverick 50.41.1.0 — Phase 2 Motion Intelligence, Contracts, and STRAP Utilization

- **Target Reference Firmware**: `maverick-50.41.1.0.bin` (`1,734,960` bytes, SHA-256 `74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80`), decompressed from `maverick-50.41.1.0.zbin` (`1,152,584` bytes, SHA-256 `1eddf82b2f97d28cad36baf494eae250130e2bd0fe54a538fca68593f8ff0c04`).
- **Address Mapping**: ARM:LE:32:Cortex rebased at `0x00049000` (`rebased_va = file_offset + 0x49000`).
- **Machine-Readable Contract**: [maverick_5041_motion_feature_contract.json](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/maverick-5041-activity/docs/research/maverick_5041_motion_feature_contract.json)
- **Clean-Room Reference Implementation**: [research_firmware_motion_contract.py](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/maverick-5041-activity/whoop/research_firmware_motion_contract.py)
- **Reproducible Binary Audit**: [maverick_5041_activity_audit.py](file:///C:/Users/ribhu/whoop-mg-client/.worktrees/maverick-5041-activity/tools/research/maverick_5041_activity_audit.py)

---

## 1. Mission 1 — Exhaustive Activity Producer & Indirect Dispatch Audit

### 1.1 Executable vs Non-Code Memory Boundaries

Across all **2,820** identified functions in the read-only Ghidra project `Maverick_50_41_Base49000_20261213-182243-639179`:

- **Executable `.text` region**: File offsets `0x000000..0x0adbdc` (rebased VA `0x049000..0x0f6bdc`). Maximum verified function VA is `0x000f6bdb` (`0x0adbdb`).
- **Non-code `.rodata` / tables / weights / init-data region**: File offsets `0x0adc00..0x1a7930` (rebased VA `0x0f6c00..0x1f0930`), including the `38,156`-byte reset init-data copy at `0x19e424..0x1a7930` mapped into SRAM `0x10060000..0x1006950c`.

### 1.2 Complete Census of On-Band Models and State Machines

Every neural network, tree ensemble, and finite-state machine identified in `50.41.1.0` was traced to its output consumer:

| Model / FSM | Topology / Type | Function VA (File Off) | Parameter Span | Output Destination & Consumer | General Sport Classifier? |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **ICM-45686 EDMP** | Hardware IMU DMP | Sensor driver / SPI | Sensor firmware | `R18 inner[49:51]` (steps), `inner[51]` (cadence), `inner[55]` (`0/1/2/0xff`) | **No** (gait only) |
| **SW Step Selector MLP** | `51 -> 32 -> 32 -> 1` float32 | `0x000bc030` (`0x073030`) | `0x162010..` (file), `2,688 + 65` floats | `alpha=0.7`, thresh `0.24` -> overrides `R18 inner[49:51]`, sets `inner[56] |= 0x10` | **No** (step source gate) |
| **HR Adaptive Weight MLP** | `45 -> 15 -> 10 -> 10 -> 1` int8 | `0x000b1234` (`0x068234`) | Scales `0x10b1a8..`, int8 `0x1a5f30..` | Clamp `[103, 113]` -> sigmoid `[0.0348, 0.9652]` into HR tracker `0x000ac6ec`/`0x000b6d0c` | **No** (HR optical/motion weighting) |
| **STRAP_FIT_DETECTOR** | XGBoost ensemble | `0x000af1dc` (`0x0661dc`) | `0x000af7e0` helpers | Threshold `0.55`, 60s vote `>0.40` -> states `0..3` (wrist fit quality) | **No** (strap fit quality) |
| **Optical Quality Trees** | 29-tree (`0x1d`) ensemble | `0x000aeaec` (`0x065aec`) | `0x000ad668` caller | `(score+2.0)*(0.5\|0.25)` clamped `[0,1]` `*255.0+0.5` -> `R18 inner[32]` | **No** (optical signal quality) |
| **HR CNN/LSTM** | Conv1D + RNN/LSTM | `0x000babc8` (`0x071bc8`) | `0x100ae8a0` state | Clamped `[30, 210]` BPM -> `0x100ae914` -> `R18 inner[14]` / `inner[29]` | **No** (heart rate) |
| **SLEEPFLAG FSM** | 4-state posture/motion | `0x000afbbc` (`0x066bbc`) | `30`-entry `0.025/0.03/0.04/0.3` | `WAKE(0)/STILL(1)/SLEEP(2)/UP(3)` -> `R18 inner[27]` bits `5..6` / `inner[73]` bits `4..5` | **No** (sleep/stillness FSM) |

### 1.3 PCONF Configuration Table & Unwired A/B Flags

Parsing the 31-entry `0x28`-byte PCONF descriptor table at file offsets `0x166fc0..0x167498` (`VA 0x001affc0..0x001b0498`, A/B config indices `8..30`) shows `0x000b1580` / `0x000b170e` actively dispatch feature IDs `1..6, 8, 10, 11, 14, 15, 17, 19..22`, while **explicitly omitting** feature IDs:

- `12`: `enable_pdaf_walk_det` (file `0x1672e0`, VA `0x001b02e0`, `w1=0x0`)
- `13`: `enable_maverick_model` (file `0x167308`, VA `0x001b0308`, `w1=0x0`)
- `16`: `enable_passive_strap_fit_gen5` (file `0x167380`, VA `0x001b0380`, `w1=0x100`)

### 1.4 Indirect Dispatch Limitation (Evidence-Qualified Verdict)

Static binary scanning in `.text` detects **681** Thumb `BLX Rm` / computed call sites via Capstone disassembly across **169** functions (plus **399** in unattributed thunks/switch/RTOS stubs; primary hubs at `0x00059b88` x11, `0x000c869c` x8, `0x00053660` x7, `0x000e106c` x7), and **542** 16-bit `BLX Rm` candidates via the lightweight linear Thumb-2 scanner in `maverick_5041_activity_audit.py`. Sampled hubs (`0x00090644` fault/crash callbacks, `0x00094ba0`, `0x00053660` CLI) are non-sport infrastructure, and all 7 outbound packet builders (`0x00098bfc` direct callers) carry no general sport ID. However, indirect dispatch tables cannot be exhaustively proven negative by static `BL` scanning alone and are disclosed explicitly in the upgraded audit output.

---

## 2. Mission 2 — Complete Firmware Motion-Feature Contracts & Reconciliation

### 2.1 `R18 dynamic_accel_g` (`inner[33..36]`) and `gravity_g` (`inner[37..48]`)

Recovered from `0x000a221c..0x000a22d4` and `0x000a308e..0x000a30a4` inside `0x000a1dd8`:

- **Input & Scaling**: Reads `int16` `(x, y, z)` samples scaled by `1/4096.0 g/LSB` (`0x000a241c`, file `0x05941c`).
- **Padding Rule**: Iterates `100` samples; whenever `i >= accel_count`, clamps index at `accel_count - 1` (**last-sample hold**).
- **`dynamic_accel_g` Formula**: Computes $\text{mag}[i] = \sqrt{x_i^2 + y_i^2 + z_i^2}$ and writes $\max_{i=1..99} |\text{mag}[i] - \text{mag}[i-1]|$ to `0x1009c8e0` (`+0x640`). This is **maximum adjacent vector-magnitude jerk/delta in `g`**, NOT variance or RMS.
- **`gravity_g` Formula**: Calls `0x000a0fdc` `(min, max, range, mean)` across `X`, `Y`, `Z`, `MAG` and stores `(x.mean, y.mean, z.mean)` into `R18 inner[37..48]`.

### 2.2 Firmware-Internal Orientation & Stillness Indicators (`0x000b2574`)

Every `5 s`, `0x000b2574` (file `0x069574`) compares `x.mean` (`+0x650`) and `y.mean` (`+0x660`) against literal thresholds (`0x000b2684..0x000b268c`):

- **Orientation Change**: `|x.mean - prev_x| >= 0.20 g` OR `|y.mean - prev_y| >= 0.12 g`.
- **Stationary Flat Indicator**: `(|x.mean| < 0.10 g) and (|y.mean| < 0.50 g)`.
- **Wire Status**: Not emitted on R18 directly, but deterministically recomputable on STRAP from `R18 gravity_g` or `R21`.

### 2.3 `R18 inner[97]`, `inner[98..101]`, and Byte-32 Disambiguation

- **Spectral Dominant Frequency (`R18 inner[97]`)**: Computed from a `2048`-point real (`1024`-bin) RFFT at `25 Hz` (`0x000ae404`), giving bin spacing `25/2048 = 0.01220703125 Hz` (`375/512 = 0.732421875 cpm/bin`), clamped to bins `[12, 782]`, encoded as `round(clamp(peak_cpm, 0, 573) * 255 / 573)`. Ratio gate `1.666` and low-frequency threshold `0.6 Hz` sit at `0x000b4074` (`file 0x06cab0..0x06cddc`).
- **Optical Channel Statistics (`R18 inner[98..101]`)**: `inner[98] = trunc(clamp(stat_b * 8, 0, 255))`, `inner[99] = trunc(clamp(stat_a * 8, 0, 255))`, `inner[100] = int8(pSNR_b)`, `inner[101] = int8(pSNR_a)` with `-128` (`0x80`) uninitialized sentinel.
- **`R18` Byte-32 Ambiguity Resolved**: In an `AA 01` Type 43/47 frame (8-byte outer header), **full-frame offset `32` (`0x20`)** equals **`inner[24]`** (low byte of `SLEEPFLAG` word `output+4` at `inner[24:28]`), whereas **`inner[32]`** (full-frame offset `40` / `0x28`) carries the **`0x000aeaec` 29-tree optical quality score `0..255`**.

### 2.4 `R16`, `R17`, `R20`, `R21`, `R22`, `R26` Protocol Reconciliation

- **`R16` (`0x000989c8`) vs `R17` (`0x0009883a`)**: `R16` carries raw 18-bit ECG (up to 500 samples) + lead `I/Q` + 11-byte `ECGStatus` (writer skips `status.additional_hr_raw` at byte `20`), whereas `R17` carries filtered 16-bit ECG (up to 100 samples). Neither carries motion sport labels.
- **`R26` (`0x0009879e`) vs `R22 tag 5`**: Both share the same 72-byte PIP optical ring buffer (`R26` emits `76B` inner anchor + 24 deltas + byte 74 assessment; `R22 tag 5` copies it into body `15..82`). Conflicts in external OpenWhoop docs (labeling R21 optical or mixing Gen4 R24 offsets) are superseded by `50.41.1.0` serializer disassembly (`R21` = 100 Hz 6-axis IMU; `R24` absent).

---

## 3. Mission 3 — Firmware-to-Wire-to-STRAP Utilization Matrix

| Signal / Field | Firmware Producer | Wire Location | STRAP Decoder (`whoop/records.py`) | Production STRAP Usage | Research / Unutilized Status & Workout Value |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **`dynamic_accel_g`** | `0x000a221c` max adj mag delta | `R18 inner[33..36]` (`f32`) | `V18Sample.dynamic_accel_g` | `activity.py`, `health.py`, `comparator.py`, `quality.py` | **Fully consumed** — peak impact / bout intensity |
| **`gravity_g` (X,Y,Z means)** | `0x000a308e` via `0x000a0fdc` | `R18 inner[37..48]` (`3xf32`) | `V18Sample.gravity_g` | Partial (`health.py` quiescence range check) | **Underutilized** — wrist orientation, cycling vs weightlifting posture |
| **`0x000b2574` orient & flat** | `0x000b2574` (`0.20/0.12/0.10/0.50g`) | Internal RAM only (recomputable) | `research_firmware_motion_contract.py` | Not in production | **Unutilized** — flat rest detection & set/posture boundary transitions |
| **`step_motion_counter` + SW bit** | EDMP HW or `0x000bc030` MLP | `R18 inner[49..50]` (`u16`), `[56]&0x10` | `V18Sample.step_motion_counter`, `auxiliary_byte(56)` | `steps.py`, `activity.py` consume count; SW bit unused | **Partial** — SW override bit separates walking-like noise vs clean steps |
| **`step_cadence` / `gait_class`** | EDMP HW step/gait | `R18 inner[51]` (`u8`), `[55]` (`u8`) | `step_cadence`, `activity_class` | Decoded; explicitly bypassed by `activity.py` | **Decoded-only** — HW STILL/WALK/RUN prior only |
| **`spectral_peak` (`inner[97]`)** | `0x000ae404` 25 Hz 2048-RFFT | `R18 inner[97]` (`u8`) | `V18Sample.auxiliary_byte(97)` | Unused downstream | **Unutilized** — periodic cadence for Rowing, Cycling, Elliptical, Running |
| **`optical_quality` (`inner[32]`)** | `0x000aeaec` 29-tree score | `R18 inner[32]` (`u8`) | `V18Sample.auxiliary_byte(32)` | Unused downstream | **Unutilized** — motion-artifact optical confidence weight |
| **`optical_stats` (`inner[98..101]`)** | `0x00097f34` (`*8` + `pSNR`) | `R18 inner[98..101]` | `auxiliary_byte(98/99)`, `psnr_b/a` | Unused downstream | **Artifact indicator only** — non-kinematic |
| **`SLEEPFLAG` (`inner[27]` b5-6)** | `0x000afbbc` 30s FSM | `R18 inner[27]` b5-6 / `[73]` b4-5 | `V18Sample.sleep_state`, `auxiliary_byte(24..27)` | Consumed in sleep quiet checks (`health.py`) | **Consumed for sleep** — sedentary gating before workout onset |
| **`R21` 6-axis 100 Hz IMU** | `0x00098694` (`1232B`) | `R21 inner[16..1231]` | `decode_v21_with_reason -> IMUBuffer` | Research-only (PR `#640`, PR `#644`) | **High-value** — 100 Hz gyro + accel for reps, sets, stroke/pedal frequency |
| **`R22 tag 6` 25 Hz + counters** | `0x000987e0` (`176B`, tag `6`) | `R22 body[5..160]` | `V22ResearchRecord.tag6_wire_fields` | Research-only | **Unutilized in MG default** (MG `enable_r22_packets=2` disabled by default) |

---

## 4. Mission 4 — Firmware `50.44.1.0` Archive Search & Physical Capture Replay

### 4.1 Local Archive Search Result (No Differential Binary Available)

An exhaustive read-only search across `C:\STRAP-MCP`, `%LOCALAPPDATA%`, `%APPDATA%`, `%USERPROFILE%\Downloads`, `%USERPROFILE%\Documents`, `%TEMP%`, four diagnostics ZIP archives, and `WHOOP_5.83.0_decrypted.ipa` confirmed that **no `50.44.1.0` firmware binary or `.zbin` archive exists locally**. Only `maverick-50.41.1.0.bin` and `maverick-50.41.1.0.zbin` are present. Cross-version binary equivalence between `50.41.1.0` and `50.44.1.0` is **not assumed**.

### 4.2 Verified Physical `50.44.1.0` Captures (`WS50_r00` MG & `WG50_r45`)

Offline CRC-32 (`AA 01` Type 43 / CMD) replay on existing local captures verifies:

1. `mg-activity-motion-20261215-153303.log` (`WS50_r00` MG, `50.44.1.0`): **12** CRC-valid Format-1 Type-43 `R21` frames (`record_index 34855992..34856003`, `unix 1797328998..1797329009`, monotonic indices, 2 warmup frames at `99/99` + 10 full blocks at `100/100` samples/s at 100 Hz, all `12/12` `writer_fixed_fields_match=True`).
2. `firmware-imu-research.log` (`WG50_r45`, `50.44.1.0`): **91** CRC-valid `R21` frames (`record_index 2658199..2658289`, `unix 1797009100..1797009190`, `91/91` `writer_fixed_fields_match=True`).
3. `mg-r22-readback.log` (`WS50_r00`) & `firmware-r22-readback.log` (`WG50_r45`): both report `enable_r22_packets=2` (disabled), `enable_r22_v4_packets=1`, `disable_pip_r26_packets=2` (R26 enabled).

---

## 5. Mission 6 — PR `#640` Integration Handoff & Validation Requirements

- **Handoff Helpers (`research_firmware_motion_contract.py`)**: Maps `R21` and `R18` contract fields directly into PR `#640`'s three feature domains (`R21_HYBRID_DOMAIN` 32-D, `MOTION_DOMAIN` 48-D, `JOINT_DOMAIN` 58-D) while exposing `stationary_flat_fraction`, `orientation_change_5s_events`, `mean_r18_spectral_cpm`, and `sw_step_override_fraction` for independent evaluation.
- **Physical Validation Requirements**: Supervised, labeled multi-sport `R21` + `R18` synchronous recordings (Walking, Running, Cycling, Rowing, Elliptical, Swimming, Weightlifting with rep/set markers) on `WS50_r00` (`50.44.1.0`) are required before promoting any heuristic or threshold into production STRAP classification.
