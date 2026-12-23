# STRAP RE V4 — Archive Hardening, Firmware Producers, IPA & R26 Morphology V2

Date: 2026-12-23  
Base: PR #720 (`3e35c430`), PR #716 (`f2193112`), `origin/main` (`8d8d5ca2`)  
Scope: Deduplicated strictly against PRs `#693`–`#720` (no re-claimed RR units, `GET_DATA_RANGE` geometry, sequence-reuse discovery, or R26 AE topology). Zero private captures, device IDs, MACs, tokens, or proprietary weights committed.

---

## 1. Phase 1 — Archive Reliability & PR Reconciliation (`#693` / `#718` / `#720`)
- **PR #718** touches `HistoryDatabase.swift` at line `1607` — completely disjoint from `commitBurst` (`448..525`).
- **PR #693** adds `mixedRevisionEvidenceUnix` inside `commitBurst:461` (plus `writeSyncCheckpoint(..., requireAdvance: burst != nil)` and `sqlite3_changes(db) != 1`) to handle **future** mixed `R26→R18` bursts, NOT already-persisted stuck receipts where `mixedRevisionEvidenceUnix == nil`.
- **Direct validation on the real stuck `history.sqlite` receipt (`recovery_pending = 1`, `3300915..3300939`)**:
  - **`25 / 25` resolved uniquely**, `0` ambiguous, `0` missing.
  - All `3` real firmware sequence-reuse entries (`2794648`, `2794659`, `2794670`) yield `distinct_inners = 2` → **safely rejected** (no false completion).
- **Hardened `HistoryDatabase.swift` `boundedLookup`** (reconciling PR #693's strict identity invariants into PR #720):
  1. SQL changed `unix > ? AND unix < ?` → **`unix >= ? AND unix <= ?`**, so boundary seconds separated by `subsec_q15` aren't falsely skipped.
  2. Tracks `boundedIdentities` across every in-window row (`V18Decoder.header` + `window.containsLive`) and aborts if `sawInWindowRow && boundedIdentities != 1` (preventing a reused sequence where one payload fails `matchingStoredSample` from falsely completing).
  3. Verifies decoded `sample.header.recordIndex == index` (guards against corrupted PK).
  - *(Note: When merging with PR #693, keep PR #693's `writeSyncCheckpoint(requireAdvance:)` alongside this `boundedLookup` fallback; native Swift XCTest execution pending macOS CI.)*

## 2. Phase 2 — Firmware `50.43.1.0` / `50.44.1.0` (**BLOCKED**)
- Exhaustive bounded search across `C:\STRAP-MCP` and `C:\Users\ribhu\Downloads` found only `maverick-50.41.1.0.bin` (`1,734,960` B) and `maverick-50.41.1.0.zbin` (`1,152,584` B). No `50.43.1.0` or `50.44.1.0` binaries exist locally; zero signature/security bypass attempted.

## 3. Phase 3 & 4 — `V2DetectionCore` Exercise Model & Sport-ID Boundary
- Confirmed `RepDetector` / `RepModel` / `PhaseRep` (`0x106ac1e4c`, `0x106ac1ec0`, `0x106ac2b10`, `0x106ac2b84`) all enforce `row_count == 0x12c (300)` (`6 s @ 50 Hz`) before invoking `0x106ac1f2c`.
- Confirmed `0x109f767b0..0x109f769e0` defines 8 calibrated WHOOP wrist presets (`whoop_{left,right}_{top,bottom}_{m,w}`) aligning accel/gyro to the CoreMotion/TrainFit frame (`accelerationG`, `rotationRate`, `rotationRateDPS`, `attitude`, `gravity`).
- `0x106ac03bc` computes `|v0|`, `|v2|`, and `dot(v0, v1)` (omitting `|v1|`), consistent with a unit `gravity` vector in `v1` (caller-level binding remains unresolved without dynamic trace).
- Local WHOOP CSV workout import (`strap.whoop.import.workouts.v1`, `227` workouts) carries `'Activity name'` (`Weightlifting: 94`, `Running: 62`, `Activity: 17`, `Walking: 16`, ...) with **no `sport_id` field**, reinforcing PR #716's boundary that the general 45-sport classifier executes remotely/server-side.

## 4. Phase 5 — Clean-Room R26 Morphology V2 (`whoop/research_r26_morphology.py`)
- DEV analysis (`FW=1 n=11,710` vs `FW=0 n=2,207`) exposed three strong weight-free discriminators: `med_mse` (`p50: 0.0120 vs 0.0216`), `beat_span_cv` (`p90: 0.3907 vs 0.5609`), and `beat_amp_cv` (`p90: 0.6700 vs 1.1886`).
- Added optional `max_beat_span_cv` and `max_beat_amp_cv` gates to `assess_window_morphology` (defaults `None` for backwards compatibility).
- **One-shot untouched holdout (`25,895` s, `331.6 µs/record` Python, zero vendor weights)**:

| Arm | Accepted (Cov) | MAE (bpm) | p95 (bpm) | Worst (bpm) | `> 15 bpm` |
|---|---:|---:|---:|---:|---:|
| Pulse V4 + FW AE gate | `6,310 (24.37%)` | `1.985` | `6.09` | `33.09` | `21` |
| **Pulse V4 + Clean-room V2 (`mse<=0.03, scv<=0.42, acv<=0.72`)** | **`5,791 (22.36%)`** | **`1.976`** | **`6.06`** | **`21.63`** | **`18`** |

*(Note: `Clean-room V2` ran atop `V26PulseShadowEstimatorV4`, which already gates `morphology_pass == 1`, so `Clean == FW & Clean`. Single-owner archive; keep shadow-only until multi-subject validation.)*

## 5. Phase 6 — SpO₂ Channel Mapping, `0x100ae914` Producer & `0x58038` Status Packing
- **Resolved `0x1009b4a8/+0x274/+0x4c8` (`50.41.1.0` `0x59fa6..0x59fcc`)**:
  - `0x58038(0)` → `+0x20` (`0x1009b4a8`, 1-based `CH1 = Green`), `0x58038(1)` → `+0x274` (`0x1009b6fc`, 1-based `CH2 = Red/IR`), `0x58038(2)` → `+0x4c8` (`0x1009b950`, 1-based `CH3 = Red/IR`). SpO₂ `0x60646` consumes `+0x274` and `+0x4c8` into `0x100ace30` / `0x100ad47c` (exact `Red` vs `IR` LED-slot assignment still needs AFE mux config).
- **Resolved `0x58038` bit-packing** of R18 `status_word` / `status_word_1` / `status_word_2` (`inner[67:73]`): bits `0..1` = channel, `4..5` = `[r1+0x20]`, `6..7` = `[r1+0x24]`, `8..11` = `[r1+0x1c]` (LED current index), `12..15` = `[r1+0x21c, 0x21e, 0x21d, 0x21f]` (`bit 13 = 0x2000` saturation).
- **Resolved `0x100ae914` producer (`0x6401a..0x6410c`)**: output of `0x71bc8`, clamped to **`[30.0, 210.0] bpm`** (`0x64034: 30.0f`, `0x640e0: 0x43520000 = 210.0f`), gated on counter `*0x100ae918 > 24`.
- **Live `0x54` / `0x97` / `0x26` scan**: Diagnostic archive (`9,669` entries) holds **`0`** `0x26` Puffin replies and **`0`** `0x24` replies for `0x54` or `0x97`. `charge_raw` remains an uninterpreted raw `u16le` pending live `0x97` capture.

## 6. Validation & Remaining Blockers
- `py_compile` (`whoop/research_r26_morphology.py`, `tests/test_re_v4_deep.py`): **PASS** (`exit=0`).
- `pytest` (RE V4, RE V3, RE Lab V2, packets, `data_range`, records, v26 anchor/cross-decoder/pulse, `ble_replay`, `device_control`, `archive_accountability`, firmware motion/sleepflag, v18 padding/writer): **`198 passed, 3 xfailed, 87 subtests passed`** (`41.67s`, `exit=0`).
- `python scripts/check_algorithm_freeze.py --base origin/main`: **PASS** (`Algorithm Regression Guard (schema 2): 16 protected regression tests present.`).
- Secret/identifier leak scan across all 4 changed files: **0 matches**.
- Native Swift/iOS XCTest: **not run on Windows** (verify in GitHub Actions macOS CI).
- **Blockers**: `50.43.1.0`/`50.44.1.0` binaries; live `0x54` & `0x97` captures (wrist semantics & `charge_raw` units); AFE mux assignment of `Red` vs `IR` for `ch=1/ch=2`; dynamic caller binding of `v0/v1/v2` and window hop; multi-subject R26 evaluation; reconcile `HistoryDatabase.swift` with PR #693 before merge.
