# WHOOP Maverick 50.41.1.0 Firmware Research — Phase 3: Validation, Hardening, and STRAP Integration

**Date:** 2026-12-15  
**Target Firmware (Reference):** Maverick `50.41.1.0` (`1,734,960` bytes, SHA256 `74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80`, static rebase `0x49000`)  
**Physical Capture Hardware:** MG `WS50_r00`, firmware `50.44.1.0` (verified separately; cross-version equivalence not assumed)  
**Scope:** Research-only (Missions 1–7). Preserves production BLE, Sleep V1, Recovery, HRV, Strain, calories, `algorithm-freeze`, and PR `#640`/`#641`/`#627` work.

---

## Executive Summary

Phase 3 closes every open Phase 2 ambiguity across the Maverick `50.41.1.0` motion-feature pipeline, resolves the full `471`-site Ghidra indirect-dispatch inventory, performs large-scale (`n = 20,790` seconds) synchronous physical `R18 + R21` cross-validation on real single-device diagnostic captures, hardens the clean-room reference implementation against float32 precision, framing, timestamp-gap, and packet-type edge cases, and establishes an honest PR `#640` feature-adapter + firmware-to-STRAP utilization matrix.

Key corrections and new evidence established in Phase 3:

1. **Mission 1 — Exact `R18 inner[97]` Spectral Peak Chain Corrected:**  
   `inner[97]` (`frame[0x69]`) is **not** `round(cpm * 255 / 573)`. Inside the optical PPG motion-harmonic matcher `0x000b4074` (fed by `0x000ae404`: `250` samples at `25 Hz` = `10.0 s` observation window zero-padded into a `2048`-point real / `1024`-bin RFFT via `arm_rfft_fast_f32` -> `arm_cmplx_mag_f32`, updated at `1 Hz`), `DAT_000b5dd0 = 573.0f` is the **upper FFT bin cap** for the 20-harmonic loop (`[21.0, 573.0)` bins = `15.38..419.68 cpm` = `0.256..6.99 Hz`), and `uStack_7c` writes **`round(fVar40)` directly in FFT bin units** (`0.732421875 cpm/bin`), clamped at **`255` bins (`186.77 cpm` = `3.1128 Hz`)** by `0x000a8b24` (file offset `0x05fb24`, caller `0x000a31a8`). Physically, `inner[97]` is a 21-second median-filtered, `±25%`/0.5 rate-limited motion-harmonic cancellation fundamental used by optical HR processing—not a strength repetition counter.
2. **Mission 2 — Indirect Dispatch 100% Categorized (`471` Ghidra Computed Sites / `0` Sport Classifiers):**  
   Ghidra read-only analysis (`isComputed() && isCall()`) across executable `.text` (`0x049000..0x0f6bdc`, `2,820` functions) identifies **471** actual computed-call instructions (`168` attributed functions + `189` unattributed), compared to `542` linear Thumb halfword candidates (`tools/research/maverick_5041_activity_audit.py`) and `681` earlier Capstone halfword candidates across inline pools. Breakdown: `302` Zephyr `LOG`/`cbprintf` vtable calls, `46` RTOS/libc/CMSIS-DSP, `34` Zephyr `device->api` driver vtables, `8` CLI/BLE/flash dispatchers, `5` sensor-region generic Heapsort/Bubblesort comparators (`0x000a8638..0x000a8770`, called only by `0x000adea0` & float array sort), and `76` kernel/BLE/shell/workqueue calls—**0** sport-classification, PCONF-branch, or alternate packet-writer indirect calls. (Remaining runtime function-pointer values inside dynamic BLE/driver structs remain non-symbolically resolved.)
3. **Mission 3 — Physical Synchronous `R18 + R21` Cross-Validation (`n = 20,790` seconds):**  
   Single-device archive `STRAP-diagnostics-95D19041-FE64-4838-A013-E7A20E3F29CF.zip` (`50.44.1.0`) yields **`20,790` unique `R21` seconds** overlapping **`20,790` exact `lag=0s` `R18` seconds** across `23` files (`16` contiguous runs `>= 12 s`):
   - **Dynamic Accel (`dynamic_accel_g`):** `lag=0s` mean abs error **`0.0000000 g`** (`float32` max `0.0000010 g`, `float64` max `0.0000008 g`) vs `0.054527 g` at `-1s` and `0.054569 g` at `+1s`.
   - **Gravity (`X, Y, Z`):** `lag=0s` `float32` error **`mean = 0.0000000 g`, `p95 = 0.0000000 g`, `max = 0.0000000 g`**.
   - **Partial & Rail Windows:** `55` partial `R21` windows (`<100` samples) match `R18` via last-sample hold; `10` rail-clipped `R21` seconds.
   - **SW Step Override & HW Gait:** `0/20,790` SW overrides in the paired subset, **`42,628 / 1,577,646` (`2.70%`)** across all `95D19041` `R18` frames; paired HW gait `{0: 19,804, 1: 976, 2: 10}`.
   - **Spectral `inner[97]` Agreement:** `1,313 / 20,790` nonzero `inner[97]` values (`0..175`); on `n = 150` sampled windows, harmonic-folded error `<= 5 bins` (`3.66 cpm`) holds in **`89/150` (`median = 4` bins)**, whereas raw unsmoothed single-window argmax has `median = 31` bins due to 21s median filtering, `±25%`/0.5 rate limiting, and PPG-harmonic selection in `0x000b4074`.
4. **Mission 4 — Contract Hardening (`whoop/research_firmware_motion_contract.py`):**  
   Implemented IEEE-754 `_f32` parity + `float32` vs `float64` precision audits, explicit partial/rail/int16 range validation, timestamp-gap suppression on 5s orientation deltas, real Format-1 (`GEN5_PROFILE` `AA01` + CRC16-Modbus) and Format-2 (`GEN4_PROFILE` `AA` + CRC8) framing replay via `whoop.framing`, and strict telemetry packet-type filtering (`{0x2B, 0x2F}`, rejecting `0x24`/`0x31`).
5. **Mission 5 — Negative Producer Confirmation for `R19/24/25/28` & `R22 tag 8`:**  
   Disassembly of scheduler `0x00094ba0` (`0x0009555e..0x00095770`) and scanning `0x00094000..0x0009a000` finds **0** producers for `R19, R24, R25, R28` (`R16, R17, R18, R20, R21, R22, R26` only). Inside `R22`, tag `8` (`0x000b1bec`, `enable_r22_v8_packets`) emits saturated uint8 `0x3b/0x3c` optical/motion error counters; `0x000a6548`'s `32`-byte packed `param_2 + 0x450` wear struct has zero wire serializer readers.
6. **Mission 6 — PR `#640` Adapter & Labelled Ablation Reality Check:**  
   Updated from `origin/pr-640` (`6dbb5452`), added the 9-signal `extract_pr640_full_adapter_features` adapter + cross-validated `evaluate_feature_ablation` framework. Checking all three local diagnostics archives (`6A13A522`, `7284D758`, `95D19041`) against WHOOP `workouts.csv` / `sleeps.csv` shows **0 labeled workout seconds overlapping the `20,790` paired `R21+R18` seconds**, and only **`"Other"` workouts (`n = 157` 60s windows, `9,720` rows with `auxiliaryDiagnostics = None`)** overlapping `R18`. On `95D19041` (`157` `"Other"` vs `250` Wake + `150` Sleep 60s windows, `n = 557`), 5-fold CV Fisher discriminant baseline reaches `F1 = 0.7578` (`BalAcc = 0.8348`), with measurable drops when removing `mean_hr` (`-0.0561`), `orient_5s` (`-0.0102`), `mean_dyn_g` (`-0.0101`), or `mean_psnr_a` (`-0.0093`). Because `R21` and `Running`/`Weightlifting`/`Elliptical` labels do not overlap in existing archives, no multi-sport accuracy claims are synthesized.
7. **Mission 7 — Full Utilization Matrix (`docs/research/strap_firmware_utilization_matrix.json`):**  
   Documents 20 firmware producer -> packet field -> Python (`whoop/records.py`, `whoop/health.py`, `whoop/activity.py`) & iOS Swift (`V18Record.swift`, `Gen5IMUBuffer.swift`, `Gen5V22Record.swift`, `Activities.swift`, `HealthMonitor.swift`, `NativeSensorSnapshot.swift`, `PhysiologicalFeatureProvider.swift`) -> SQLite persistence -> validation -> remaining opportunities.

---

## Reproducible Verification Commands

```powershell
python tools/research/maverick_5041_activity_audit.py --firmware C:\STRAP-MCP\firmware\maverick-50.41.1.0.bin --zbin C:\STRAP-MCP\firmware\maverick-50.41.1.0.zbin
python scripts/check_algorithm_freeze.py --base origin/main
python -m unittest discover -s tests -t . -v
```
