# STRAP V27 — Exhaustive `342`-Function `SIGPROC` DSP Constant Screening (`50.41.1.0`)

Date: 2027-01-01 · Base: `origin/main` (`7dc91a3073c1dc44353881063eb71338ec3149b2`, **independent PR**)  
Target: `maverick-50.41.1.0.bin` (`f:0x057000..0x076000`, `VA 0x0a0000..0x0bf000`, `BASE = 0x49000`).  
**No binary equivalence with `50.44.1.0` is assumed. Zero proprietary weights or tables committed.**

---

## Deduplication Check
- Extends V26 (`PR #797`, `FIRMWARE_RE_MASTER_COVERAGE.md`) by screening **all `342` `BL`-targeted functions** inside core `SIGPROC` (`f:0x057000..0x076000`) for physiological frequency/DSP constants (`0.04 Hz` LF, `0.15 Hz` LF/HF, `0.4 Hz` HF, `0.08–0.42 Hz` resp band, `25/2048 = 0.012207 Hz/bin`, `π`/`2π`, `60000 ms/min`, `0.03662`).
- Previously known hits confirmed and skipped: `0x0a6548` (wear detect), `0x0a9cdc` (adaptive LMS/notch filter), `0x0af1dc` (`STRAP_FIT_DETECTOR`), `0x0afbbc` (`SLEEPFLAG`), `0x0b4074` (motion-harmonic fundamental), `0x0b9f84` (gait/phase producer, `FIRMWARE_GAIT_PRODUCER_TRACE_20261214.md:98`).

---

## 1. All `17` DSP-Tagged Functions Inside Core `SIGPROC` (`342` Screened)

| VA | File off | Size | Constant Tags | Classification |
| --- | --- | ---: | --- | --- |
| `0x0a6548` | `0x5d548` | `7,772 B` | `0.15, 0.4` | `ALREADY_KNOWN` (wear detect) |
| `0x0a9cdc` | `0x60cdc` | `420 B` | `0.73242, π, 2π, 60` | `ALREADY_KNOWN` (LMS motion cancellation) |
| `0x0a9ff8` | `0x60ff8` | `2,500 B` | `0.03, 0.35..0.95, 50/78/100/110/118` | **New triage:** HR/PPG candidate selector (`callers 0x0ab004, 0x0ab14c`) |
| `0x0ab418` | `0x62418` | `340 B` | `0.03, 0.04, 0.2` | Companion motion/gating helper (`0x0ac462`) |
| `0x0ac324` | `0x63324` | `252 B` | `0.4, 0.73242` | Spectral bin helper (`0x0a93a0`) |
| **`0x0ae380`** | `0x65380` | `132 B` | `0.08, 0.42, 2π, 4π, 999` | **Exact `250`-sample Blackman window** (`0.42 − 0.5 cos(2πn·4/999) + 0.08 cos(4πn·4/999)`) — **NOT** a `0.08–0.42 Hz` resp band! |
| `0x0aecf0` | `0x65cf0` | `36 B` | `0.01221` | `25 / 2048 Hz/bin` helper |
| `0x0af1dc` | `0x661dc` | `1,444 B` | `0.01221, 0.4, 0.55, 42, 60, 90` | `ALREADY_KNOWN` (`STRAP_FIT_DETECTOR`) |
| `0x0afbbc` | `0x66bbc` | `1,232 B` | `0.025, 0.03, 0.04, 0.3` | `ALREADY_KNOWN` (`SLEEPFLAG`) |
| `0x0b2d34` | `0x69d34` | `284 B` | `0.05, 0.15` | Stats helper (called by `0x0b4074`) |
| `0x0b4074` | `0x6b074` | `8,048 B` | `0.02, 0.03662, 0.04, 0.4` | `ALREADY_KNOWN` (motion-harmonic fundamental) |
| **`0x0b9d44`** | `0x70d44` | `320 B` | `30, 60, 0.62832 (2π/10), 1.2566 (4π/10)` | **New triage:** `60 s` split-period 2-harmonic `sin/cos` evaluator called `4×25` times by `0x0ba56a..0x0ba5a0` (gait/phase `0x0b9f84` family) |
| `0x0b9e84` | `0x70e84` | `104 B` | `±32768, 2π` | Int16 trig helper |
| `0x0b9eec` | `0x70eec` | `152 B` | `2π, 65537` | Phase/LUT helper |
| `0x0b9f84` | `0x70f84` | `1,040 B` | `0.03162, 0.05623, 2π, 4π, 6π` | `ALREADY_KNOWN` (gait/phase producer) |
| **`0x0bc070` / `0x0bc098`** | `0x73070` | `404 B` | `0.46, 0.54, 2π` | **New triage:** shift register + odd-length **Hamming window** FIR bank (max `64` taps) |
| `0x0bc4e4` | `0x734e4` | `292 B` | `0.1, 0.24, 0.3, 0.35, 0.4, 0.7` | Dual-channel filter init (`0x0bc562` → `0x0bc45c` ×2, `0.5f` defaults) |

---

## 2. Reproducible Negative Result (Respiratory Band Constants)
- Across all `342` `BL`-targeted functions in core `SIGPROC`, **zero** previously undocumented respiratory-rate estimators (`0.08–0.50 Hz` / `6–30 rpm` bandpass + peak tracker) surfaced from float-constant screening.
- The deceptive `0.08` + `0.42` hit (`0x0ae380`) is a **Blackman window** (`0.42 + 0.08 = 0.50`).
- **Caveat:** As in V4, neither absence of strings nor absence of literal float constants proves complete absence of respiratory processing (e.g., neural/tree paths or phone/cloud processing).

---

## 3. Verification & Boundary
- Documentation-only PR; `scripts/check_algorithm_freeze.py --base origin/main` PASS (`16` protected tests).
- Firmware RE is **not** declared complete (`183 / 324` `SIGPROC` functions remain unannotated; see PR `#797`).
