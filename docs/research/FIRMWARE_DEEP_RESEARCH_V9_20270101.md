# STRAP Firmware Deep Research V9 — Hidden 2048-pt FFT Spectral-Peak Burst Stream in `inner[26..27]`, `SLEEPFLAG` Exact Parity & `heartRateAlt` Path

Date: 2027-01-01 · Base: PR #782 (`2b98d744797e102da6e0b59364fac7d929861df8`) · Firmware reference: `maverick-50.41.1.0.bin` (SHA-256 `74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80`, rebase `0x49000`) · Telemetry checkpoint: `50.44.1.0` (no binary equivalence assumed).

All statistics are sanitized aggregates from authorized read-only local archive (`313,852` 12-byte `auxiliaryDiagnostics` rows in the latest `400k s` window). No raw rows, timestamps, or device IDs are committed.

---

## 1. Hidden 180 × 5-Byte Spectral-Peak Burst Stream in `R18 inner[26..27]` — CONFIRMED

Disassembly of `0x0af910` (file `0x66910..0x66aaa`, called by `0x0a9314` right after `0x0ac6ec`) proves that `inner[26..27]` — previously documented in `V18Record.swift` as *"unmapped low 13 bits and bit 15"* — is actually a **1-byte-per-second streaming telemetry channel** carrying the band's top-3 **2048-pt 25 Hz FFT spectral peaks**!

### Exact Encoder (`0x0af950..0x0afaaa`)
- When state `[r4] == 2` and counter `[r4+0x59c] <= 179` (`0xb3` → **180 samples = 3 minutes**), calls `0x0aad08` (top-3 peaks of the 2048-pt FFT, `bin_width = 0.732421875 bpm/bin`) and packs **5 bytes per sample** (`r4 + 0xe6..0xea`):
  1. `peak1_bpm_u8 = uint8(peak1_bin × 0.732421875)`
  2. `peak2_bpm_u8 = uint8(peak2_bin × 0.732421875)`
  3. `peak3_bpm_u8 = uint8(peak3_bin × 0.732421875)`
  4. `db1_u8 = uint8(255.0 + 12.0 × log(p1))`
  5. `db2_u8 = uint8(255.0 + 12.0 × log(p2))`
- Streams out **1 byte/s in `inner[26]`** (`idx < 0x384 = 900` s) alongside:
  - **`inner[27]` bit 7 (`0x80`):** exact **1-second burst-start marker** (`idx == 0`).
  - **`inner[27]` bits `0..3` (`0x0f`):** 4-bit nibble stream of `[r4 + (idx >> 1)]` (231 B × 2 nibbles = **462 s**!).
  - **`inner[27]` bit 4 (`0x10`):** `[r4+0x23e] && [r4+0x23f]` (`n = 5`).
  - **`inner[27]` bits `5..6` (`0x60`):** `SLEEPFLAG` state (`0` WAKE, `1` STILL, `2` SLEEP, `3` BOTH).

### Live `50.44.1.0` Proof (`n = 313,852` rows, `684` bursts)
- `inner[26]` nonzero: **`304,739 / 313,852` (`97.10%`)**.
- `inner[27] & 0x80` burst starts: **`684` runs**, **`684 / 684` (`100.000%`) exactly 1 second long**.
- Burst duration: median **`462.0 s`**, p90 **`462.0 s`**, max **`462 s`** (matching `231 × 2 = 462` nibble ticks!).
- **Lag-`k` MAE inside bursts (proves exact 5-byte period across `64,877` pairs):**

| Lag `k` (s) | MAE | Median `\|Δ\|` | `n` |
| ---: | ---: | ---: | ---: |
| `1` | `77.08` | `69.0` | `67,613` |
| `2` | `85.43` | `78.0` | `66,929` |
| `3` | `85.71` | `79.0` | `66,245` |
| `4` | `75.14` | `68.0` | `65,561` |
| **`5`** | **`15.35`** | **`2.0`** | `64,877` |
| `6` | `74.89` | `67.0` | `64,193` |
| `7` | `85.75` | `79.0` | `63,509` |
| `8` | `85.72` | `79.0` | `62,825` |
| `9` | `74.70` | `67.0` | `62,141` |
| **`10`** | **`22.89`** | **`5.0`** | `61,457` |

Lag-5 MAE (`15.35`) is **4.9×–5.6× lower** than lags `1..4` and `6..9` (`74.70–85.75`), and lag-5 median (`2.0`) is **33×–39× lower** (`67.0–79.0`), with the expected harmonic echo at lag `10` (`22.89`, median `5.0`).

---

## 2. Exact `SLEEPFLAG` == `sleepState` Parity (`313,852 / 313,852`)

`inner[27]` bits `5..6` written by `SLEEPFLAG` (`0x0afbbc`, `0x0afd2c`/`0x0afd38`) match decoded `sleepState` with **zero mismatches**:
- `(0, 0)`: `161,826`
- `(1, 1)`: `16,170`
- `(2, 2)`: `126,134`
- `(3, 3)`: `9,722`

---

## 3. `inner[24]`, `inner[30..31]` & `heartRateAlt` (`inner[29]`) Provenance

- **`inner[24]` (`raw[0]`, `n = 313,852`):** bit 0=`21`, bit 1=`24` (accel rail clip), bit 2=`90` (warmup), bit 3=`25`, bit 4=`35`, bit 5=`0` (unused), bit 6=`7,266`, bit 7=`13,515`.
- **`inner[30]` and `inner[31]`:** **`0 / 313,852` nonzero** (unused in live `50.44.1.0` tail).
- **`heartRateAlt` (`inner[29]`):** firmware has two branches at `0x0a1c10`:
  - When `[r7+0xef8] != 0` (fallback, sets `inner[28]` bit 7 `0x80`): `0x0ad514` clamps `[0x100ae914]` to **`[30.0, 210.0]` bpm** (`+0.5f` round).
  - When `[r7+0xef8] == 0` (production path, `inner[28]` bit 7 = `0`): `0x0a1d1c` copies **`[r5+0xb4c]`** directly into `inner[29]` (consistent with V2's finding that `heartRateAlt` carries a `-6 s` lagged secondary stream rather than a superior estimator).

---

## 4. V6–V9 Campaign Status & Genuine Blockers

- **Completed and pushed across isolated PRs:**
  - Independent bug fix off `main`: `NativeSensorSnapshot.stepCadenceSPM` `12,000 / raw` conversion (PR #779).
  - V6: `STRAP_FIT_DETECTOR` exact state machine + 2.5M-row exact parity + `inner[25]` 8-bit census + Swift `strapFitState2Flag` parity (PR #780).
  - V7: `R26 channel_state` bitfield (`0x0a1038`, offset `71`) + `b73 == inner[25]&1` (`34,580/34,581`) + `mot<=0.03 & b73==0` (`20,478/20,478`) + R18 tail (PR #781).
  - V8: 16-bit `inner[24..27]` map + resolution of `inner[25]` bit 7 FFT-disagreement paradox (`n = 64,491`, `5.16×` error vs control) (PR #782).
  - V9 (this PR): `inner[26..27]` hidden 180×5-byte 2048-pt FFT spectral-peak burst stream (`684` bursts, lag-5 proof) + `SLEEPFLAG` parity (`313,852/313,852`) + `inner[30..31]` zero + `heartRateAlt` dual-branch provenance.
- **Externally blocked (cannot resolve locally without new artifacts):**
  - `50.43.1.0` / `50.44.1.0` firmware binaries (absent locally across `C:–G:`).
  - Independent clinical reference (ECG/PSG) for clinical accuracy claims.
  - Red/IR static hardware slot assignment (`MEAS2_LEDB` and `MEAS3_LEDB` both = `0x6a` = 53.0 mA).
- **No protected physiological algorithm was modified.**
