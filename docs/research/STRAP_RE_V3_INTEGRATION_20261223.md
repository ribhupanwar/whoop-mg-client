# STRAP RE V3 — Verified Evidence Conversion & Protocol Integration

Date: 2026-12-23  
Base: PR #716 (`f2193112`), targeting `main` (`origin/main` @ `8d8d5ca2`)  
Scope: Convert verified reverse-engineering evidence into minimal, backward-compatible Python/Swift protocol & archive-sync improvements, clean-room R26 morphology tooling, and IPA preprocessing parity fixtures. Zero proprietary model weights, private captures, device IDs, MAC addresses, or tokens committed. No band pointer/ACK mutation, auth/signature bypass, or algorithm-freeze guard changes.

---

## 1. Summary of Changes (Production vs. Disabled Research)

### Production-Ready (Backward-Compatible)
- **`whoop/packets.py`**:
  - `GET_BODY_LOCATION_AND_STATUS` (`0x54`): preserves `location_raw`; adds `revision_supported` (`body[0] == 1`) and `on_body` (`bool | None`, only when `body[0] == 1` and `body[3] in (0, 1)`).
  - `GET_DATA_RANGE` (`0x22`): adds `revision_supported` and `is_all_zero_failure` (`[1] + 64*0`).
  - `GET_BATTERY_PACK_INFO` (`0x97`): adds `charge_raw: u16le` at `body[24:26]` (matches `whoop-rs@5cd06bc2` `responses.rs:219-245` and `eid=109` width; pending live `0x97` wire capture).
  - `decode_type40` (`0x28`): kept as **direct `ms`** after definitive MG wire proof below.
- **`whoop/data_range.py`** & **`ios/Strap/Protocol/DataRangeResponse.swift`** (Python/Swift parity):
  - Added `is_valid_revision` / `isValidRevision`, `is_all_zero_failure` / `isAllZeroFailure`, `expected_free_records` / `expectedFreeRecords` (`15 * max(0, total_pages - pages_behind)`), and `has_consistent_free_records` / `hasConsistentFreeRecords`.
- **`ios/Strap/Protocol/BandCommandResult.swift`**:
  - Added `case 0x54: "GET_BODY_LOCATION_AND_STATUS"`, plus `Gen5BodyLocationResponse` and `Gen5BatteryPackInfoResponse` parity decoders.
- **`ios/Strap/Band/LiveHeartRateState.swift`**:
  - Documented direct-`ms` Type-40 wire proof (no behavioral change).
- **`ios/Strap/Band/HistoryDatabase.swift`**:
  - Minimal duplicate-safe fallback in `commitBurst`: when `expectedArchiveUnix == nil && expectedArchiveSubsecQ15 == nil` (due to sub-second jitter across a burst gap), queries `history_sequence_evidence` strictly inside `(lowerUnix, upperUnix)` (`<= 4_096 s`) and resolves **only** if `matchingStoredSample` matches the full 112-byte payload, `window.containsLive(..., sameSlotRetransmission: false)` passes, and the match is unique (`count == 1`). *(Note: overlaps draft PR #693 — reconcile before merge.)*

### Research-Only / Disabled in Production
- **`whoop/research_r26_morphology.py`**: Clean-room R26 self-consistency morphology estimator (zero vendor weights; shadow only).
- **`tools/research/re_v3_ipa_parity_fixtures.json`**: Clean-room Float32 parity fixtures for `V2DetectionCore` 9-channel packing and 11-channel z-score normalization (zero weights).
- **`tests/test_re_v3_integration.py`** & updated **`tests/test_re_lab_v2_parity.py`**.

---

## 2. New Verified Findings

### Item 1 — Firmware `50.44.1.0` Artifact (**BLOCKED**)
- Re-verified `C:\STRAP-MCP\firmware\` contains only `maverick-50.41.1.0.bin` (`1,734,960` B, SHA-256 `74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80`) and `maverick-50.41.1.0.zbin` (`1,152,584` B, SHA-256 `1eddf82b2f97d28cad36baf494eae250130e2bd0fe54a538fca68593f8ff0c04`). Neither `50.43.1.0` nor `50.44.1.0` binaries exist locally; `50.43.1.0`→`50.44.1.0` binary diff remains blocked.

### Item 2 — R26 Autoencoder Topology (`50.41.1.0`, NO Weights Extracted) & Clean-Room Estimator
- **`0x7d128..0x7d25a` topology decoded**:
  - `0x7cd80` / `0x7cdb4`: **int16-weight × float32-activation** dot products (`ldrsh` + `vcvt.f32.s32` + `vfma.f32`), reversed kernel in decoder, with per-layer float scale `s13` (`vfma.f32 s15, s0, s13`).
  - `0x7ce20`: ReLU; `0x7ccfc`: 2D transpose (max 96 floats).
  - Stack: `Enc1 1→8 (k=6, s=2) + ReLU` → `Enc2 8→16 (k=6, s=2) + ReLU` → `Transpose [6,16]→[16,6]` → `Mid1 16→8` → `Mid2 8→16` → `Transpose [16,6]→[6,16]` → `Dec1 16→8 (k=6) + ReLU` → `Dec2 8→1 (k=6, outputs 24 floats) + ReLU`.
  - Both `x[0..24]` and `x_hat[0..24]` are zero-initialized (`0x6913c`/`0x69148`), so `x_hat[24] == 0.0f` matches secant-detrended endpoint `x[24] == 0.0f` inside `0x7cd44` 25-point MSE.
- **Clean-room estimator (`whoop/research_r26_morphology.py`)** — zero vendor weights, rejects flat/non-positive beats (fixing the `0x691ba..0x691d6` zero-sum acceptance quirk), evaluated on `42,125` contiguous non-saturated 8-second 25 Hz R26 windows (single-owner local archive, detrended parabolic autocorr pulse):

| Stratum | `n` | Coverage | MAE (bpm) | Bias (bpm) | p95 (bpm) |
|---|---:|---:|---:|---:|---:|
| Accepted pulse (no morph gate) | 10,780 | 25.6% | 2.53 | +1.40 | 7.18 |
| Motion (`> 0.03 g`) + pulse | 229 | 0.5% | 12.57 | +11.37 | 81.71 |
| Still + FW `morph=1` + pulse | 10,360 | 24.6% | 2.15 | +1.01 | 6.48 |
| Still + Clean-room `morph=1` + pulse | 10,415 | 24.7% | 2.27 | +1.17 | 6.74 |
| Still + FW `morph=1` & Clean-room `morph=1` | 10,236 | 24.3% | **2.14** | +1.02 | **6.42** |
| Still + FW `morph=1` & Clean-room `morph=0` | 124 | 0.3% | 3.05 | -0.29 | 13.69 |
| Still + FW `morph=0` & Clean-room `morph=1` | 179 | 0.4% | 9.65 | +9.40 | 25.75 |

*Limitation*: Single-owner archive; self-consistency alone accepts 179 regular non-cardiac artifacts that the firmware's trained beat-shape prior rejects (`MAE 9.65 bpm`). Kept in shadow mode.

### Item 3 — SpO₂ Ambiguous `98` (`0x62`) Extra Sideband Audit
- Read-only check across all `pct` rows in `95..100` (`history.sqlite`, `50.44.1.0` checkpoint) confirmed `98` (`n=528`, `sleep={32: 527, 33: 1}`, `ta1_med=32.40`, `ta2_med=32.90`, `runs=198`, `run_med=2.0`, `run_max=30`) is indistinguishable from `97` (`n=852`, `ta1_med=32.40`, `ta2_med=32.90`, `run_med=2.0`, `run_max=27`) and `99` (`n=294`, `ta1_med=31.50`, `ta2_med=32.60`, `run_med=2.0`, `run_max=22`) on `cardiacFlags`, `hrQualityFlags`, `sleepStateByte`, `tempAux1/2`, and run lengths.
- **Conclusion**: Individual wire-level fallback `98` remains indistinguishable without raw AC/DC zero-state evidence. Do **not** filter or discard `98%`.

### Item 4 — IPA `5.83.0` (`V2DetectionCore`) Metadata & Parity Fixtures
- Pointer scan of `__DATA_CONST` located witness-table slot `0x10b892ce0 → 0x106ac0ef0` (tail-branch thunk to `0x106ac03bc`). Swift nominal descriptors at `0x10aa27504..0x10aa275b8` resolve to module `V2DetectionCore` (`com.motra.detection.v2` / `com.trainfit.detection`): `Classifier`, `RepModel`, `RepDetectorKernelProtocol`, `PhaseRepDetectorKernelProtocol`, `ClassifierPrediction`, `RepDetection`, `PhaseWindow`.
- Confirmed `V2DetectionCore/Signal.swift` contains `decimateTo50Hz` and `madgwick`/`mahony` fields (`userAcceleration`, `rotationRate`, `gravity`, `attitude`, `quaternion`).
- Exact 9ch packing (`0x106ac0454..0x106ac0510`) and 11ch `(x - mean) / std` Float32 loop (`0x106ac2080..0x106ac2148`, no epsilon clamp) pinned in `tools/research/re_v3_ipa_parity_fixtures.json`. Caller-level binding of `v0/v1/v2` remains unresolved.

### Item 5 — General Sport-ID Producer Boundary
- Confirmed `V2DetectionCore` / `V2DetectionCoreML` (`ActivityClassifierCoreML.swift`, `RepDetectorKernel.swift`) handles Strength Trainer exercise/rep detection only, with `com.motra.detection.v2` / `com.trainfit.detection` provenance. No local 45-sport runtime found; backend DTO boundary established in PR #716 stands unchanged.

### Item 6 — Type 40 (`0x28`) RR Interval Units (**SOLVED — DIRECT `ms`**)
- Audited `17,825` real WHOOP MG rev-2 Type-40 frames (`8,695` with RR) from the local diagnostic archive:
  - Same-second overlap with R18 (`0x2f 0x12`): **`n = 8,691`**.
  - **Exact RR tuple equality**: **`8,690 / 8,691` (`99.9885%`)**.
  - Same-length beat pairs (`n = 10,708`): median ratio `1.000000` (mean `0.999992`).
    - Direct `ms` (**STRAP**): **`10,707 / 10,708` exact `0 ms` delta**, **`MAE = 0.006 ms`**, `bias = -0.006 ms`.
    - `1/1024 s` ticks (`whoop-rs@5cd06bc2`): **`MAE = 19.999 ms`**, `bias = -19.999 ms` (`-2.34%` systematic error).
  - Lag check (`r18_unix = t40_unix + lag`): `-2: 23/4718`, `-1: 21/4766`, **`0: 4998/4999`**, `+1: 23/4798`, `+2: 21/4758`.
- **Verdict**: Keep direct `ms` in both Python and Swift. Do **not** apply `1000/1024` scaling to Type 40.

### Item 7 — Archive Retention Forensics (`history.sqlite`, Read-Only)
1. **`3` duplicate `history_sequence_evidence` entries (`2794648`, `2794659`, `2794670`)** are **NOT** duplicate BLE replays: each pair has `distinct_unix = 2` and `distinct_inner = 2`, separated by `+8 s`, `+32 s`, `+219 s` right as R18 transitions from a valid HR (`94`, `67`, `69` bpm) to `HR = 0` (`b24_27 = 00000000`) followed by 10 seconds of `b24 = 0x04` optical-reset warm-up. The band reused the previous `record_index` on lock-loss/re-entry, and STRAP's `(device, sequence, unix, inner)` PK correctly kept both records.
2. **Stuck `history_burst_receipt` (`recovery_pending = 1`, `3300915..3300939`)** — **root cause found & fixed**:
   - All `25 / 25` indices are already uniquely present in `history_sequence_evidence` inside `1797917318..1797917358`.
   - `seq=3300935` and upper bound `seq=3300940` had `subsec_q15 = 4587` vs `4259` (+10 ms jitter), so `HistoryTransferEngine.swift:361` left `expectedArchiveUnix = nil`, preventing `HistoryDatabase.commitBurst` from ever clearing the receipt.
   - Fixed with the bounded unique-match fallback in `HistoryDatabase.swift` (native Swift XCTest execution pending iOS CI).

### Item 8 — `GET_DATA_RANGE` (`0x22`) Real Wire Verification
- Across **`1,981`** real MG `0x22` exchanges in the local diagnostic archive:
  - Every query emits `status=2` pending (`len=3, b0=0`) followed by `status=1` success (`len=67, b0=1`, trailing `body[65:67] = 0000` on `1,981/1,981`).
  - **`free_records == 15 * (total_pages - pages_behind)`** holds on **`1,981 / 1,981` (`100.00%`)** responses (`all_zero_rev1 = 0`).
- Zero `0x54` or `0x97` responses were present in this archive; `0x54` revision check is corroborated by `50.41.1.0` strings and `0x97` `charge_raw` by `whoop-rs@5cd06bc2` and `eid=109` field width.

---

## 3. Validation
- `python -m py_compile` on all edited/new Python modules: **PASS**.
- `pytest` (RE V3, RE Lab V2 parity, packets, data_range, records, v26 cross-decoder/anchor/pulse): **`152 passed, 3 xfailed, 69 subtests passed`**.
- `pytest` extended protocol/firmware regression suite (`test_ble_replay`, `test_device_control`, `test_device_identity`, `test_clock_drift`, `test_archive_accountability`, `test_fallback_dating`, `test_capture_reader`, `test_compact_capture`, `test_firmware_motion_descriptor`, `test_firmware_sleepflag_evidence`, `test_v18_rr_padding_171`, `test_v18_writer_evidence`): **`74 passed, 20 subtests passed`**.
- `python scripts/check_algorithm_freeze.py --base origin/main`: **PASS** (`schema 2`, `16` protected regression tests present).
- Native iOS/watchOS XCTest build & run: **NOT run on Windows** (must be verified in GitHub Actions macOS CI).

## 4. Remaining Blockers
- Owner-authorized `50.44.1.0` (and `50.43.1.0`) firmware binaries for binary diff.
- Live `0x54` and `0x97` wire captures for final field/unit confirmation.
- Red vs IR static mapping for `0x100ace30`/`0x100ad47c` and RAM producer of `0x100ae914`.
- Caller-level semantic binding of `v0/v1/v2` and window hop upstream of `0x106ac03bc`.
- General 45-sport classifier runtime (no local CoreML runtime; consistent with backend inference).
- Reconcile `ios/Strap/Band/HistoryDatabase.swift` with open draft PR #693 before merge.
