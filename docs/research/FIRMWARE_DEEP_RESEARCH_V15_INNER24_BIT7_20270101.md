# STRAP Firmware Deep Research V15 — Exact Semantics & Live Validation of `R18 inner[24]` Bit 7 (`state == 3` Direct-Seed HR Fallback)

Date: 2027-01-01 · Base: `origin/main` (`7dc91a3073c1dc44353881063eb71338ec3149b2`, **independent PR**)  
Firmware analyzed: authorized `maverick-50.41.1.0.bin` (`BASE = 0x49000`, SHA-256 `74b52a33...1e80`).  
Live archive: `925,483` R18 seconds with 12-byte `auxiliaryDiagnostics` (`aux12[0] == inner[24]`) + `signalQualityLogVariance`, plus `6,804` matched seconds against the separate `Type-40` `live_rr_record` stream (**NOT** clinical ECG).  
**No binary equivalence between `50.41.1.0` and `50.44.1.0` is assumed.**

---

## Deduplication Check
- **Closest prior work on `origin/main`:**
  - `MAVERICK_5041_ACTIVITY_CLASSIFICATION_BOUNDARY_20261215.md` and `R18_SPECTRAL_SOURCE_CHAIN_20261214.md` identified `0x000b4074` (`f:0x6b074`) as the 25 Hz motion-harmonic cancellation fundamental extractor outputting a `0xb8`-byte summary struct.
  - `whoop/records.py:293` (`cardiac_byte24_bit6_raw`) and `ios/Strap/Protocol/V18ReferenceCardiacBit6.swift` decoded `inner[24]` bit 6 (`0x40`).
- **What is genuinely new:**
  - Zero prior references on `origin/main` or PRs `#774`–`#789` to `0x0abbf0` (`f:0x62bf0`), `0x0b9b28` (`f:0x70b28`), `[r5+0x1c9c]` (`0x0b4074` `out+0xa4`), or **`inner[24]` bit 7 (`0x80`)** semantics and validation.
  - Complete instruction-exact trace of the 4-branch HR estimator selector (`0x0abbf0`) + `inner[24]` bit 7 live census (`n = 925,483`) + stratified `Type-40` validation (`n = 6,804`) + negative control showing `inner[24]` bit 6 unstratified error is Simpson's confounding.

---

## 1. Instruction-Exact `50.41.1.0` Mechanism (`0x0abbf0` -> `0x0acb3e..0x0acb5a`)

At `0x0acb22..0x0acb2a`, `0x0ac6ec` calls `0x0abbf0(r0 = [r5 + 0x1c9c], r1 = sp + 0x74)`:
- `out+0x00` (`sp+0x74`): time-domain `60 / mean_IBI` float HR (`0x0ac438` → `arg6 + 0xda0` = `0x100abfd0 + 0xda0 = 0x100acd70`, read at `0x0ac7e2..0x0ac7ea`; full proof in V16).
- `out+0x04` (`sp+0x78`): secondary cross-channel spectral bin (`0x0ab9fc`, active when `[r0+0x19e4] < [r0+0x19e0] * 0.47315` and `![r0+0x1ca2]`).
- `out+0x08` (`sp+0x7c`): primary locked FFT bin (`[r5 + 0x1c98]`).
- `out+0x0c` (`sp+0x80`): dominant FFT peak bin (`0x0abb0c`).
- `r0` (`[r5 + 0x1c9c]`): sole writer `0x0ab9d6` copies `uint32(s18 + 0.5)` from `0x0b4074` `out+0xa4` (`sp+0x324`), the rounded 3-channel consensus motion-harmonic fundamental bin (`0` when no 3-channel consensus exists).

Four-branch priority order in `0x0abbf0` (`out+0x14` -> `sp+0x88`):
1. `out+0x08 != 0`: `hr = bin * 0.732421875`, **`state = 2`**, gain `0.1f`.
2. Else `out+0x04 != 0`: `hr = bin * 0.732421875`, **`state = 1`**, gain `0.1f`.
3. Else `out+0x00 > 0.0f && r0 == 0`: `hr = out+0x00`, **`state = 3`** → **ORs `0x80` into `inner[24]` at `0x0acb3e..0x0acb5a`** and makes `0x0b9b28` smooth the FFT peak-energy tracker as `0.1 * new + 0.9 * prev`.
4. Else: `hr = out+0x0c * 0.732421875`, **`state = 4`**, gain `0.01f` if `peak_count > 5 && r0 == 0` else `0.1f`.

---

## 2. Live Census & Stillness-Fallback Paradox (`n = 925,483` with `aux12 + sq`)

| Bit | `n` | `%` | `HR==0` % | RR cov % | `sq <= -5.2` % | `sq > -3.5` % | `mot_avg` (g) | `b25.b7` % |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `none (0)` | `863,262` | `93.28%` | `0.00%` | `56.59%` | `33.91%` | `17.51%` | `0.0711` | `2.79%` |
| `bit 0` | `109` | `0.01%` | `7.34%` | `0.00%` | `0.00%` | `100.00%` | `0.2226` | `0.00%` |
| `bit 1` | `151` | `0.02%` | `2.65%` | `0.00%` | `0.00%` | `80.13%` | `8.5524` | `0.00%` |
| `bit 2` | `543` | `0.06%` | **`100.00%`** | `0.00%` | `0.00%` | `100.00%` | `0.2408` | `2.21%` |
| `bit 6` | `24,639` | `2.66%` | `0.22%` | **`86.33%`** | **`45.22%`** | `15.05%` | `0.0202` | `9.44%` |
| **`bit 7`** | **`39,140`** | **`4.23%`** | `0.05%` | `58.28%` | **`0.00%`** | `16.40%` | **`0.0106`** | **`38.44%` (`13.8×`)** |

### Stratified `(sq, inner[25].b5, inner[24].b7)` Matrix (`n = 925,483` & `Type-40` `n = 6,804`)

| `sq` band | `b5` | `b24.b7` | `n` (`aux12`) | RR cov % | HR jump `>=5 bpm/s` | `RR jump >250 ms` % | `Type-40` `n` | `Type-40` MAE | `>=10 bpm` % |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `<= -5.2` | `0` | `0` | `284,066` | `95.84%` | `0.000%` | `0.00%` | `1,808` | `2.187` | `0.50%` |
| `<= -5.2` | `0/1` | **`1`** | **`0`** | — | — | — | **`0`** | — | — |
| `-5.2..-3.5` | `0` | `0` | `184,380` | `64.57%` | `0.013%` | `9.66%` | `2,753` | `5.775` | `10.39%` |
| **`-5.2..-3.5`** | **`0`** | **`1`** | **`10,476`** | **`82.93%`** | **`0.076%` (`5.8×`)** | **`3.94%`** | **`48`** *(20 h / 13 d)* | **`12.083` (`2.09×`)** | **`33.33%` (`3.21×`)** |
| `-5.2..-3.5` | `1` | `0` | `243,100` | `35.51%` | `0.070%` | `23.37%` | `1,619` | `16.006` | `39.53%` |
| `-5.2..-3.5` | `1` | `1` | `22,245` | `56.21%` | `0.054%` | `12.02%` | `185` | `18.566` | `46.49%` |
| `> -3.5` | `1` | `0` | `154,268` | `8.51%` | `0.302%` | `49.37%` | `238` | `29.576` | `80.25%` |
| `> -3.5` | `1` | `1` | `6,315` | `25.26%` | `0.556%` | `41.74%` | `30` | `34.067` | `83.33%` |

**Why this matters:** In `(-5.2..-3.5, b5=0)`, `inner[24].b7=1` looks *still* (`0.0106 g`) and yields *cleaner* RR intervals (`82.93%` cov, `3.94%` RR jumps), yet HR error vs `Type-40` jumps **`3.21×` (`33.33%` vs `10.39%`)**, HR jumps `>=5 bpm/s` rise **`5.8×`**, and `inner[25].b7` fires **`13.8×`** more often. Reduced RR variance alone would miss this HR fallback.

---

## 3. Negative Control — `inner[24]` Bit 6 Is Simpson's Confounding
- Unstratified `Type-40`: `bit 6 = 1` (`n = 197`) looks worse (`MAE 12.335` vs `8.464`, `>=10 bpm 31.47%` vs `18.12%`).
- Stratified by `(sq_band, b5)`: `bit 6 = 1` has **lower** error in both clean bands (`le_-5.2, b5=0`: `1.420` vs `2.203`, `0.00% >=10`; `-5.2..-3.5, b5=0`: `4.432` vs `5.899`, `6.67%` vs `10.83%`). Do **not** flag `inner[24]` bit 6 as degraded HR.

---

## 4. Implementation & Verification
- Added non-gating Python/Swift diagnostic parity:
  - `whoop/accuracy/hr_selector_flags.py`
  - `ios/Strap/Analysis/HRSelectorFlagDiagnostics.swift`
  - `tools/research/v15_inner24_bit7_fixtures.json`
  - `tests/test_hr_selector_flags.py`
  - `ios/StrapTests/HRSelectorFlagDiagnosticsTests.swift`
- Zero protected algorithms modified (`scripts/check_algorithm_freeze.py --base origin/main` PASS).
- Windows host has no macOS `xcodebuild`/`XCTest`; Swift validated via static delimiter balance and Python parity tests.
