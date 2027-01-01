# STRAP Firmware Deep Research V10 — Spectral-Peak Burst Decoder, `inner[25]` Cross-Stream Validation & `R20`/`R21` Variability

Date: 2027-01-01 · Base: PR #783 (`b7c72ef3169d28b681ad28011254109fd79c163c`) · Firmware reference: `maverick-50.41.1.0.bin` (SHA-256 `74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80`, rebase `0x49000`) · Telemetry checkpoint: `50.44.1.0` (no binary equivalence assumed).

> **Reference-stream disclaimer:** `Type-40` `live_rr_record` is a **separate telemetry stream**, NOT clinical ECG ground truth.

---

## 1. Two Final `50.41.1.0` Disassembly Closures

1. **Why V9 live bursts cap at `462 s` (`0x0afab2`):**
   - `cmp r3, #0x1cc` resets the burst index, capture counter `[r4+0x59c]`, and active flag `[r4+0x5a4]` at **`460` (`0x1cc`) seconds** — stopping the `900`-byte `inner[26]` stream after `92` complete 5-byte frames (`460 s`).
   - Simultaneously, `0x0afb08..0x0afb6e` quantizes a **`75`-sample (`3 s × 25 Hz`) 24-bit signed difference snapshot** into `230` bytes and streams 2 nibbles/byte (`460 s`) in `inner[27]` bits `0..3`.
2. **Exact meaning of `inner[25]` bit 6 (`0x40`, `0x0abab8..0x0abafc`):**
   - Runs `0x0aad08` peak finder with threshold `0x3ea1e89b = 0.31623` (**`-10.0 dB`**, `10^(-10/20)`), counts competing FFT spectral peaks, smooths through ring `0x100ae794`, and sets **`inner[25]` bit 6 when smoothed peak count `> 5`** (multimodal/noisy PPG spectrum).

---

## 2. Independent `Type-40` Cross-Stream Validation (`n = 414,659` matched seconds)

Error metric: `|R18.heartRate − Type40.live_rr_HR|` (bpm):

| `inner[25]` bit | Meaning | ON `n` | ON MAE | ON RMSE | ON `>=10 bpm` | OFF MAE | OFF RMSE | OFF `>=10 bpm` | Ratio |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `0` | `[r3+0xd78]!=0` (R26 b73 gate) | `56,682` | `13.883` | `22.616` | **`35.57%`** | `4.735` | `10.462` | `8.29%` | **`4.29×`** |
| `3` | `STRAP_FIT_DETECTOR == 2` | `0` | — | — | — | `5.986` | `12.822` | `12.02%` | — |
| `4` | Ch1 FFT peak/floor `< 5.0` | `3,898` | **`21.242`** | **`29.394`** | **`58.39%`** | `5.841` | `12.561` | `11.58%` | **`5.04×`** |
| **`5`** | **Ch2 FFT peak/floor `< 10.0`** | `120,853` | `12.743` | `21.032` | **`32.75%`** | **`3.206`** | **`7.077`** | **`3.49%`** | **`9.38×`** |
| **`6`** | **`> 5` FFT peaks above −10 dB** | `48,916` | **`17.413`** | **`25.793`** | **`46.81%`** | `4.457` | `9.871` | `7.37%` | **`6.35×`** |
| `7` | `\|HR − FFT_2048_peak\| > 10 bpm` | `17,969` | `8.551` | `15.099` | **`21.67%`** | `5.869` | `12.710` | `11.58%` | **`1.87×`** |

When `inner[25]` bit 5 is **OFF** (`n = 293,806`, `70.9%` of matched live-RR seconds), **`>= 10 bpm` disagreement is only `3.49%` (MAE `3.206 bpm`)** — rising **`9.38×` to `32.75%`** when bit 5 is ON.

---

## 3. `R20` / `R21` Byte-Variability Summary (`n = 197` each)

- **`R20` (`2,128 B`):** `1,779` constant bytes (`1,714` always `0`), **`349` variable bytes**.
- **`R21` (`1,232 B`):** `22` constant bytes (`12` always `0`), **`1,210` variable bytes**.

---

## 4. Additive Diagnostic Implementation (Zero Protected-Algorithm Changes)

- **Python:** `whoop/accuracy/spectral_burst.py` (`decode_cardiac_flag_diagnostics`, `parse_spectral_bursts`, `MAX_SPECTRAL_BURST_SECONDS = 460`) + `tests/test_spectral_burst_and_flags.py`.
- **Swift:** `ios/Strap/Protocol/V18Record.swift` (`ppgGateBit0Flag`, `ch1SpectralRatioLowFlag`, `ch2SpectralRatioLowFlag`, `multimodalPeaksFlag`, `fftHRDisagreementFlag`, `spectralBurstStartFlag`) + `ios/StrapTests/V18WireSnapshotTests.swift`.
- **Fixtures:** `tools/research/v10_type40_cross_stream_fixtures.json`.
- **No protected physiological algorithm was modified.**
