# V32 — Model B Resolved (Embedded Conv1D Front-End of Model A) & Unified Firmware ML Architecture (`2027-01-01`)

> **Scope & Safety:** Authorized read-only clean-room analysis of `maverick-50.41.1.0.bin` (`base 0x49000`). **Zero proprietary model weights, node thresholds, leaf values, personal sensor rows, device IDs, or timestamps are exported.** Binary equivalence with `50.44.1.0` is NOT assumed. Protected algorithms (`docs/ALGORITHM_FREEZE.md`) are untouched.

## 1. Deduplication & Correction of V26 (`PR #797`)
- **Finding:** V26 (`PR #797`) reported two separate FP16 neural models — "Model A" (`42,757` params) and "Model B" (`330` params, `0x100e24e8..0x100e2814`).
- **Instruction-exact correction (`0x0bb828..0x0bb9b6` + `0x0babc8`):** **There is NO separate "Model B."**
  - A firmware-wide 32-bit pointer scan confirms **zero** references to `0x100e24cc..0x100e2850` outside `0x0bb348` (`0x0bb6d0..0x0bbaf0`).
  - Inside `0x0bb348` (`0x0bb836..0x0bb8ee`), `0x100e24e8..0x100e2814` is stored directly into `0x100e2a14` → wrapped by `0x100e31a4` → written to **`[ModelA + 0x48]`** (`str r0, [r1, #0x48]`, where `ModelA = 0x100ae8a0`).
  - **`0x100e2a14` descriptor fields:**
    - Conv1D layer 1: `in_ch = 7`, `out_ch = 8`, `kernel = 5`, `stride = 2`, `out_len = 13`, bias `0x100e2574` (`len 8`).
    - Conv1D layer 2: `in_ch = 8`, `out_ch = 16`, `kernel = 3`, `out_len = 13`, bias `0x100e2744` (`len 16`).
    - Wrapper `0x100e31a4`: `in_len = 25`, `in_ch = 7`, `out_ch = 16`, `out_len = 13`, flattened output = **`208` (`0xd0`) floats**.
  - `0x0babc8` (`Model A` inference) loads `[r4 + 0x48]` at `0x0bac40`, runs this `7×25 → 8×13 → 16×13` Conv1D encoder, feeds its output into the `52`-unit LSTM and dense head (`0x0ba9f8`), and emits a **single scalar float HR (`>= 30.0 bpm`, checked at `0x0ad034`)**.
  - **Model A also performs built-in NaN imputation (`0x0badcc..0x0badda`) and per-feature z-score standardization `(x − mean) / std` when `std > 0` (`0x0bade8..0x0bae08`).**
  - **`0x0ba990` (`104 B`)** is the min-max `[0, 1]` scaler (`1e-8` epsilon, `25` floats) called 6× by `0x0bab28` when packing the `7 × 25` input window.
  - **`0x0bb2c8` (`76 B`)** resets Model A's hidden/cell state buffers and counters (`0x10067eb8 = INT32_MIN`, `0x100e23f4 = 0`, `0x100e23f8 = 0`).

## 2. Unified Clean-Room Map of All `maverick-50.41.1.0.bin` Physiological Models & Estimators

| # | Component | Entry / Init VA | Architecture (No Weights) | Inputs | Output & Wire Field | Role / Trigger | Prior Status |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | **Model A** (incl. former "Model B") | `0x0babc8` / `0x0bb348` | Conv1D (`7→8→16`, `208` floats) + `52`-unit LSTM + Dense (`43,087` FP16 params total) | `7×25` min-max window (`0x0bab28`) + `136`-slot vector (`0x0bbae8`) | Scalar float HR `>= 30 bpm` (`[sp+0x48]`) | Primary neural HR estimator | V26 (`#797`); **Model B folded into Model A (V32)** |
| 2 | **Residual HR GBDT** | `0x0b9c44` (`f:0x70c44`) | `200` trees, depth `8`, `12`-bit quantized | `397 → 255` selected features (`0x0b768c`) | HR residual adjustment | Refines HR estimate (`0x0ad36c`) | V11/V12 (`#786`, `#788`) |
| 3 | **Model D** (Temporal HR GBDT) | `0x0aea18` (`f:0x65a18`) | `119` trees, depth `2..8` (avg `7.79`), `22,045` internal / `22,164` leaves | `225 / 249` features across `3×83` frames (`t, t−5 s, t−10 s`) | `uint8` BPM → `0x0abd10` (`±10 bpm/s` slew, `[25, 210]`, EMA) | Degraded-signal HR path when `inner[32] <= 239` | V30 (`#801`) |
| 4 | **Model E** (Optical Quality) | `0x0aeaec` (`f:0x65aec`) | `29`-tree ensemble | `50` optical/motion features (`0xc8` B) | `uint8` `0..255` → **`R18 inner[32]`** | Optical quality score; gates Model D (`<= 239`) | `ALREADY_KNOWN` (`FIRMWARE_V18_SIGNAL_CLASSIFIER`) |
| 5 | **Model C** (PIP Autoencoder) | `0x0c6128` (`f:0x7d128`) | 1D Conv AE `1→8→16 → Dense → 16→8→1` (`3,168` i16 + `137` f32 = `6,884 B`) | `25`-pt peak-normalized pulse (`0x0b2130`) | `MSE < 0.0005` → `R26` morphology pass | Pulse-shape anomaly check | `ALREADY_KNOWN` (`PIP_RECONSTRUCTION_MODEL`) |
| 6 | **Wrist-Fit Detector** | `0x0af1dc` (`f:0x661dc`) | Tree classifier + `60`-entry ring (`0.55f` proba, `<=0.40f` conf) | `18` features + `(42, 90)` motion gate | State `0..3` → **`R18 inner[73]` bits 2–3** (`fit==2` → `inner[25].b3`) | Band-fit / optical contact state | V5/V6 (`#778`, `#780`) |
| 7 | **PDAF Kalman Filter** | `0x0b07b0..0x0b2574` | 1D state-space HR tracker | Spectral peaks + motion | `ln(var [Hz²])` → **`R18 inner[105..108]`** (`signalQualityLogVariance`) | Continuous HR tracking & uncertainty | V3/V4 (`#776`, `#777`) |
| 8 | **Time-Domain IBI Extractor** | `0x0ac438 → 0x0ae638` | `400`-sample peak/trough extractor | PPG waveform | `60 / mean_IBI` (`0x100acd70`) + **`inner[25].b0 == R26[73]`** | Fallback HR (`state==3` → `inner[24].b7`) & IBI clamp/ratio flag | V15/V16 (`#790`, `#791`) |
| 9 | **Spectral Harmonic Selectors** | `0x0b35b4`, `0x0b2e50` | `2048`-pt FFT (`0.732421875 bpm/bin`) + top-3 burst stream | PPG + accel spectra | **`inner[25].b5/b6/b7`** + `inner[26..27]` `180×5 B` stream | Harmonic/motion interference detection | V8–V10 (`#782`–`#784`) |

## 3. STRAP Telemetry & Utilization Impact
- **New firmware understanding:** Eliminates the spurious "Model B" mystery and establishes the complete end-to-end `50.41.1.0` model hierarchy (5 ML models + 1 fit-detector tree + 3 classical estimators).
- **Telemetry implications:** Model A and the Residual HR GBDT emit **no** separate wire-level activation byte in R18; their combined behavior is observed only indirectly through `heartRate`, `signalQualityLogVariance` (PDAF), `inner[24].b7` (IBI fallback), `inner[25].b0/b3/b5/b6/b7`, and `inner[32]` (Model E / Model D gate).
- **Actionable STRAP code change:** None justified (no new wire field exposed; protected algorithms remain unchanged).
