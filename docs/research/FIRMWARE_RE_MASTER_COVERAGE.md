# STRAP Firmware RE Master Coverage Audit (`maverick-50.41.1.0.bin`, V26)

Date: 2027-01-01 · Base: `origin/main` (`7dc91a3073c1dc44353881063eb71338ec3149b2`, **independent PR**)  
Target binary: `C:\STRAP-MCP\firmware\maverick-50.41.1.0.bin` (`1,734,960` bytes, SHA-256 `74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80`, load base `VA = 0x049000`, code range `f:0x000000..0x0b0000` / `VA 0x049000..0x0f9000`).  
Ghidra projects confirmed present: `Maverick_50_41.gpr` and `Maverick_50_41_Base49000_20261213-182243-639179.gpr` under `C:\STRAP-MCP\firmware\ghidra-projects`.  
**No binary equivalence with `50.44.1.0` is assumed. Zero proprietary weights or tables are committed.**

---

## Phase 1 — Explicit Function-Level Coverage Matrix

**Explicit denominator:** **`2,748` identifiable Thumb functions** in `f:0x000000..0x0b0000` (`2,603` `BL`-validated targets + `145` prologue-only indirect/callback entries). Cross-referenced against `1,419` `.rodata` ASCII strings (`>= 4` chars, `f:0x0b0000..end`) and all `50.41.1.0` research docs across `origin/main` + PRs `#774`–`#796`.

**Overall matched coverage:** **`311 / 2,748` (`11.32%`)** documented (strictly honest; does **NOT** imply completion).  
**Core `SIGPROC` (`f:0x057000..0x076000` / `VA 0x0a0000..0x0bf000`):** **`141 / 324` (`43.5%`)** documented, **`183` still `UNEXPLORED`**.

| Subsystem | Total | Documented | `UNEXPLORED` | `NON_PHYSIOLOGICAL` | `KNOWN_LIBRARY` (cand.) |
| --- | ---: | ---: | ---: | ---: | ---: |
| `OTHER_UNLABELED` | `1,749` | `106` | `1,643` | `0` | `0` |
| `KNOWN_LIBRARY_CANDIDATE` (`f >= 0x98000`) | `547` | `30` | `0` | `0` | `517` |
| **`SIGPROC_UNLABELED`** | **`324`** | **`141`** | **`183`** | `0` | `0` |
| `NON_PHYSIOLOGICAL` (string-tagged) | `85` | `14` | `0` | `71` | `0` |
| `SENSOR_DRIVER_AFE` | `20` | `5` | `15` | `0` | `0` |
| `HR_PPG_CARDIAC` | `11` | `8` | `3` | `0` | `0` |
| `IMU_MOTION_GAIT` | `7` | `6` | `1` | `0` | `0` |
| `TEMPERATURE` | `3` | `0` | `3` | `0` | `0` |
| `SLEEP_AND_FIT` | `1` | `1` | `0` | `0` | `0` |
| `ECG_BP` | `1` | `0` | `1` | `0` | `0` |
| **TOTAL** | **`2,748`** | **`311` (`11.32%`)** | **`1,849`** | **`71`** | **`517`** |

*(Binary 64 KB entropy profile confirms `0x0b0000..0x0cffff` is `88%–92%` ASCII `.rodata`, `0x160000..0x18ffff` has entropy `7.63–8.00` — compressed/quantized Flash model weights & tables — and `0x1a0000+` is sparse padding.)*

---

## Phase 2 & 7 — Genuinely New V26 Clean-Room Discoveries

### Deduplication Check
- Closest prior work: `MAVERICK_5041_PHASE2_MOTION_CONTRACTS_AND_UTILIZATION_20261215.md:31` listed `0x000babc8` (`f:0x71bc8`, `0x100ae8a0`) as a single-line `"Conv1D + RNN/LSTM"` entry; PRs `#786`/`#788` documented the `200`-tree residual GBDT (`0x0b9c44`).
- **What is genuinely new (zero prior hits on `origin/main` or `#774`–`#796`):**

1. **Complete FP16→FP32 Dequantized Neural Architecture (`0x0bb348` / `f:0x72348`, dequantizer `0x0bb314`):**
   - **Model A (`tensors [0..18]`, `42,757` FP16 params, Flash `0x195852..0x1aaf7e`):**
     - Dense `170 → 93` (`15,810 + 93`) → Dense `93 → 32` (`2,976 + 32`) → **`52`-unit 4-gate LSTM** (`4 × 52 × 98` weights + `6 × 52` biases/norm params) → Dense `52 → 42` (`2,184 + 42`) → Dense `42 → 21` (`882 + 21` + `21` output).
   - **Model B (`tensors [20..31]`, `330` FP16 params, Flash `0x193e2a..0x193fbe` → SRAM `0x100e24cc..0x100e2814`):**
     - Previously **completely undocumented** tiny network: `5 → 7` (`35 + 7`) → `7 → 8` (`56 + 3×8`) → `3 → 8` (`24 + 8`) → `8 → 16` (`128 + 3×16`). Loaded into the same descriptor struct (`0x100ae8a0`).
2. **Sharp Complementarity Between Neural Model A (`0x0bbae8`) and Residual GBDT (`0x0b9c44`):**
   - `0x0bbae8` (`f:0x72ae8`, `1,340 B`) gathers **`170` float slots (`0..169`, `0` missing)** into Model A:
     - **`136` distinct slots** from `0x0b768c`'s `397`-float vector: `[0..99] = 70`, `[100..199] = 57`, `[200..299] = 9`, **`[300..396] = 0`**.
     - Plus **`10` distinct slots** from `r1` (`0..9`).
   - Compare with V12's GBDT (`0x0b9c44`): **`187 / 197` (`94.9%`)** density in slots **`200..396`**. Model A consumes **short-term/instantaneous features (`0..199`)**, while the residual GBDT adds **long-window rolling statistics (`200..396`)**.
3. **All `7` Multi-Scale Rolling Context Windows (`0x0b6930` / `f:0x6d930`):**
   - **`10 s`, `30 s`, `60 s`, `300 s` (5 min), `1,200 s` (20 min), `30 s`, `240 s` (4 min).**
4. **Largest Unexplored `SIGPROC` Function Identified (`0x0a4a1c`, `6,844 B`, caller `0x0a2aea`):**
   - `SIGPROC` **6-channel optical AGC scheduler/controller** (`SIGPROC: opt_ch_en[%u] = %d, agc_scheduled = %d, agc_sched_cnt = %u\n`, `r2 = 0..5`).
5. **Multi-Harmonic Cardiac Peak-Selection Engine (`0x0b35b4`, `2,752 B` + `0x0b2e50`, `1,892 B`):**
   - Uses `0.73242 bpm/bin` (`25×60/2048`), `0.03 g` stillness gate, harmonic ratios `1.2 / 1.3 / 1.35 / 1.4`, and band gates `38 / 62 / 130 / 260 bpm`, feeding lock state `[r4+0xca4]`.
6. **Runtime Band Feature-Flag Table (`VA 0x001affc0`, `8 × 0x28 B`):**
   - `sigproc_wear_detect`, `enable_rfid`, `max_collection_backlog`, `cont_collection_mode`, `whoop_live_hr_in_adv_ind_pkt`, `whoop_live_2_hrm_devices`, `enable_raw_data_w_ecg`, `dorset_detection_period_min`.

---

## Phases 3–6 — Unexplored Physiological Function Inventory (Key Subsystems)

| Subsystem | Notable Unexplored Functions | Evidence / Boundary |
| --- | --- | --- |
| **Respiratory** | `0` string-tagged unexplored functions | Absence of strings does **not** prove absence of respiratory processing (e.g., inside unlabeled `SIGPROC` or phone/cloud). |
| **SpO₂ / Optical** | `0x0a4a1c` (`6,844 B`, 6-ch AGC), `0x0a43d8` (`1,136 B`, 6×12 slot table) | Red/IR static slot identity remains externally blocked (`MEAS2_LEDB == MEAS3_LEDB == 0x6a`). |
| **Temperature** | `0x064b08` (`temp_sensors_ao.c`, `64 B`), `0x07ecfc`/`0x07eef8` (`ITEST_TEMP_SENSORS`) | AO wrapper & integration tests only; no hidden compensation algorithm found by string xref. |
| **Sleep & Fit** | `0` string-tagged unexplored functions | `STRAP_FIT_DETECTOR` (`0x0af1dc`), `SLEEPFLAG` (`0x0afbbc`), and `0x0b9c44` mapped. |
| **HR / PPG (`SIGPROC`)** | `183` unlabeled functions remaining (top: `0x0a9ff8` `2,500 B`, `0x0b35b4` `2,752 B`, `0x0b2e50` `1,892 B`, `0x0a08dc` `1,280 B`, `0x0bc070` `1,036 B`, `0x0b6588` `936 B`) | `0x0b35b4`/`0x0b2e50` triaged above; `0x0bc070` uses Hamming constants (`0.54, 0.46, 2π`). |
| **IMU / Motion / Gait** | `0x08cdf4` (`3,048 B`, continuous collection mode 0/1/2), `0x065e5c` (`ICM45686`) | Driver/mode control; no duplicate classifier added. |
| **ECG / BP** | `0x0c3000` (`ecg_control_ao.c`, `56 B`) | Thin active-object wrapper. |

---

## Remaining External Blockers
1. `50.43.1.0` / `50.44.1.0` firmware binaries absent locally (only `50.41.1.0` exists).
2. Independent clinical ECG / PSG ground truth (`Type-40` is a separate telemetry stream).
3. Physical Red/IR LED slot assignment (`MEAS2_LEDB == MEAS3_LEDB == 0x6a`).
4. Local macOS `xcodebuild` / `XCTest` runner (pending GitHub CI).
5. **Firmware RE is NOT declared complete:** `183 / 324` (`56.5%`) of core `SIGPROC` functions and `1,643` `OTHER_UNLABELED` functions remain unannotated (though most practical telemetry-exporting outputs in `R18`/`R26` are now mapped).

---

## Verification
- `tests/test_v26_fw_coverage_fixtures.py` and `scripts/check_algorithm_freeze.py --base origin/main`.
- Zero proprietary weights, personal rows, timestamps, or protected-algorithm edits committed.
