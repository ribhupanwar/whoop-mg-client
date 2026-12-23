# STRAP RE V4 — Archive Hardening, IPA Contract, R26 Qualification & SpO₂ Producers

Date: 2026-12-23  
Base: PR #720 (`3e35c430`), PR #716 (`f2193112`), `origin/main` (`8d8d5ca2`)  
Scope: Deduplicated strictly against PRs `#693`–`#723` (no re-claimed RR units, `GET_DATA_RANGE` geometry, sequence-reuse discovery, or R26 AE topology). Zero private captures, device IDs, MACs, tokens, or proprietary weights committed.

---

## 1. P0 — Archive Production Safety & PR Consolidation (`#693` / `#718` / `#720` / `#722`)
| PR | `HistoryDatabase.swift` region | Status |
|---|---|---|
| `#718` (`bd26b3e3`) | line `1607` (`poolBatchSize = 256` autorelease batching) | Completely disjoint from `commitBurst` |
| `#693` (`48e39c53`) | `mixedRevisionEvidenceUnix` (future `R26→R18` bursts) + `writeSyncCheckpoint(requireAdvance:)` + `sqlite3_changes(db) != 1` (also picked up `#722`'s first `boundedLookup`) | **Fully reconciled into `#722`**: `HistoryTransferEngine.swift` `mixedRevisionEvidenceUnix` + `HistoryDatabase.swift` `lookup` (`storedIdentities == 1`, clearing `matches[index] = nil` on conflict) + `requireAdvance: burst != nil` + hardened `boundedLookup` |
| `#720` (`3e35c430`) | `boundedLookup` (exclusive `unix > ? AND unix < ?`) | Superseded by hardened `#722` below |
| `#722` (this PR) | `boundedLookup` inclusive `unix >= ? AND unix <= ?`, `SELECT unix, inner`, corrupt/mixed-version/mismatched-`rowUnix` fail-closed, `matches[index] = nil`, `sample.header.recordIndex == index`, plus `mixedRevisionEvidenceUnix` & `requireAdvance: burst != nil` | Native Swift regression test extended with case 5 (`mixedRevisionEvidenceUnix` unique + conflict fail-closed); XCTest requires macOS CI |

- **Read-only replay of the real stuck `history.sqlite` receipt (`recovery_pending = 1`, `25` gaps, `unbounded = False`)**:
  - `PR #720 (exclusive)`: **`(25, 0, 0)`** (`ok`, `ambiguous`, `missing`); `0` gaps currently fall on boundary seconds.
  - `PR #722+#693 (inclusive + strict identity)`: **`(25, 0, 0)`**; all `3` real firmware sequence-reuse entries (`2794648`: `8s`, `2794659`: `32s`, `2794670`: `219s`) have `distinct_inners = 2` → **safely rejected**.
  - Checkpoint snapshot (counts only): `seq=839, rx=601, durable=601, ack=40870, gaps=0, missing=0, corrupt=0`.

## 2. P0 — `V2DetectionCore` Inference Contract (IPA `5.83.0`, zero weights)
Fixture: [re_v4_ipa_presets_and_preproc_fixtures.json](../../tools/research/re_v4_ipa_presets_and_preproc_fixtures.json) (coordinated with TITAN Lab V5 PR #723; no duplicate classifier edits).

- **`PreprocConfig` defaults (`0x106a4fad0..0x106a4fb45`, `0x109c05290..0x109c052a8`, `0x109926e80`)**:
  - `repHz = 50`, `repWindowSamples = 300` (`6.0 s`), `repStrideSamples = 10` (`0.2 s`, 96.7% overlap), `clsWindowSamples = 100` (`2.0 s`), `clsHopSamples = 25` (`0.5 s`, 75% overlap), `catchUpSamples = 300`, `resumeReplaySamples = 4500` (`90 s`), `motionSegmentGapSeconds = 0.1`, `inputChannels = 9`, `frameNative = false`, `repAttitudeSource = .sensorAttitude`.
- **CoreML input tensor shapes**: `ActivityClassifierCoreML` `[1, 100, 9]` (`0x106ac0714..0x106ac0734`); `RepDetectorKernel` `[1, 300, 11]` (`0x106ac1fc4..0x106ac1ff8`).
- **All 8 `SensorFramePreset` transforms (`0x106a4eda8..0x106a4f4b0`, `[0x88]=2` verified at `0x109c051d0..0x109c05260`)** — pure diagonal `±1` sign-flips, `axisMap = [0, 1, 2]`:
  - `whoop_left_top_w`: accel `(+1,+1,-1)`, gyro `(-1,-1,+1)` | `whoop_left_top_m`: accel `(-1,-1,-1)`, gyro `(+1,+1,+1)`
  - `whoop_left_bottom_w`: accel `(+1,-1,+1)`, gyro `(-1,+1,-1)` | `whoop_left_bottom_m`: accel `(-1,+1,+1)`, gyro `(+1,-1,-1)`
  - `whoop_right_top_w`: accel `(-1,+1,-1)`, gyro `(-1,+1,-1)` | `whoop_right_top_m`: accel `(+1,-1,-1)`, gyro `(+1,-1,-1)`
  - `whoop_right_bottom_w`: accel `(-1,-1,+1)`, gyro `(-1,-1,+1)` | `whoop_right_bottom_m`: accel `(+1,+1,+1)`, gyro `(+1,+1,+1)`
- **`v0 / v1 / v2` binding**: `__swift5_fieldmd` confirms `NormalizedMotion` / `ProcessedMotionSample` carry `userAcceleration`, `rotationRate`, `gravity`, `attitudeDegrees` (`FusedSample` adds `quaternion`). Because `0x106ac03bc` computes `|v0|`, `|v2|`, and `dot(v0, v1)` (omitting `|v1|`), `v0=userAcceleration, v1=gravity, v2=rotationRate` is **inferred, not dynamically traced** (callers dispatch via protocol witness thunk `0x106ac0ef0`).

## 3. P1 — R26 Morphology Qualification (Selection vs Estimation)
Evaluated on **identical `200`-sample `V4._inner._wave` buffers** (`26,554` R26 `flags=0x80` records paired with R18 HR, single-owner archive; **both splits previously inspected — shadow-only, not ready for production promotion**):

| Arm (`DEV n=13,277` / `HOLD n=13,277`) | DEV Accepted (Cov) | DEV MAE / Worst / `>15` | HOLD Accepted (Cov) | HOLD MAE / Worst / `>15` |
|---|---:|---:|---:|---:|
| `Lab V4` (FW AE gate) | `3,262 (24.57%)` | `2.169` / `133.93` / `26` | `3,363 (25.33%)` | `2.257` / `35.95` / `25` |
| `Lab V5` (`FW AE + mse<=0.08`) | `3,262 (24.57%)` | `2.169` / `133.93` / `26` | `3,363 (25.33%)` | `2.257` / `35.95` / `25` |
| `V4 + Clean-V1` (`mse<=0.04`) | `3,233 (24.35%)` | `2.156` / `133.93` / `26` | `3,327 (25.06%)` | `2.250` / `35.95` / `25` |
| `V4 + Clean-V2` (`mse<=0.03, scv<=0.42, acv<=0.72`) | `3,103 (23.37%)` | `2.131` / `133.93` / `23` | `3,223 (24.28%)` | `2.248` / `35.95` / `25` |
| Dropped only by `Clean-V2` (`FW=1, V2=0`) | `159 (1.20%)` | `2.908` / `24.06` / `3` | `140 (1.05%)` | `2.458` / `11.62` / `0` |
| `Clean-V2 ONLY` (NO FW AE gate) | `3,167 (23.85%)` | `2.179` / `133.93` / `28` | `3,270 (24.63%)` | `2.285` / `35.95` / `26` |
| `FW=0` extra admitted by `Clean-V2` | `64 (0.48%)` | `4.522` / `19.81` / `5` | `47 (0.35%)` | `4.853` / `19.13` / `1` |

- **Conclusion**:
  - `Lab V5` (`max_template_mse = 0.08`, `min_beats = 2`) rejected **`0 / 6,625`** `Lab V4`-accepted windows — identical to `Lab V4`.
  - On identical `200`-sample windows, `Clean-V2` performs **pure selection, not better estimation** — on holdout, the `140` dropped windows had `MAE = 2.458` and **`0` errors `> 15 bpm`**, leaving all `25` `>15 bpm` errors and `worst = 35.95` untouched.
  - Running `Clean-V2` **without** firmware AE weights reaches near-parity (`+0.010` DEV / `+0.028` HOLD MAE), admitting `64`/`47` noisier `FW=0` windows (`MAE 4.52–4.85`).
- **Individual `>15 bpm` outlier forensics (`DEV 26`, `HOLD 25`; zero threshold tuning)**:
  - **R18 quality flag (`qf != 5`)**: **`22/26` (84.6%) DEV** and **`24/25` (96.0%) HOLD** (`46/51 = 90.2%` overall) carry non-5 R18 HR quality flags.
  - **Rapid R18 transition lag (`r18_span >= 15 bpm` in `±10 s`)**: **`5/26` DEV** and **`18/25` (72.0%) HOLD**; `5/26` DEV and `9/25` HOLD resolve to `<= 5 bpm` error within `±10 s` (e.g., `est=62.0, r18=98.0, prev=106.0 → next=87.0`; `est=71.6, r18=91.0, prev=95.0 → next=80.0, bestLag=+10 s, err=1.4`).
  - **Non-octave subharmonic & spike cluster (DEV only)**: `-61.8 / -61.0 / -60.5` are a **`1/3×` subharmonic** (`est=30.0..30.5`, `r18=91..92`, `lag=49.23..49.97`, `corr=0.85`, `qf=4`, `ss=2`), and `+133.9` is a `2.52×` spike (`est=221.9`, `r18=88.0`, `lag=6.76`, `qf=2`).
  - **Saturated / post-gap**: `0/26` DEV and `0/25` HOLD had `saturated=True` or `dt > 2 s`. `1.5×/0.67×`: `0/26` DEV, `4/25` HOLD.
  - **Conclusion**: Remaining outliers are dominated by lagged/low-confidence R18 references during recovery drops plus one `1/3×` DEV subharmonic; keep R26 shadow-only and halt morphology/octave-harmonic threshold tuning.
  - **Offline benchmark lag consideration (`R18(t + d) - R26(t)`, NOT a production timestamp correction)**: R18 exhibits an observed ~`+4 s` reporting/smoothing lag relative to `V26PulseShadowEstimatorV4`'s causal trailing `8 s` window (`DEV ALL`: `2.17 → 1.70`, `HOLD ALL`: `2.26 → 1.513`, `HOLD >15: 25 → 11`, `HOLD STEADY >15: 0`). Causal production timestamps must **never** be shifted forward.
  - **No `qf == 5` filtering**: `hrQualityFlags` spans `0..15` (`~5–10%` each); keeping only `qf == 5` retains just `5.1%` DEV / `5.7%` HOLD coverage and falsely rejects `94.9%` (`2,855/3,007`) DEV / `94.3%` (`2,889/3,064`) HOLD of `≤ 5 bpm` windows.
  - **Disabled pending independent validation**: Higher-order (`1/3×` / `2.52×`) harmonic diagnostics (caught `3/3` DEV `1/3×` and `1/1` DEV `2.52×`, `0` HOLD false triggers), R26 pulse candidates, and TITAN candidates remain disabled.

## 4. P1 — Optical Sensor & SpO₂ Completion (`maverick-50.41.1.0.bin`)
- **AFE & channels**: `MAX86176` confirmed (`0xafee3..0xaffdf`); `0xd62c0` logs `green (CH1) 42 mA`, `Red/IR (CH2/3)` (`5 s on / 9:55 off`, `Red 127.5 mA / IR 53 mA`). `MEAS1..MEAS6` register names sit at `0x165806..0x1659e0`, and `0x59fa6..0x59fcc` writes `0x58038(0..2)` R18 status words (`bit 13 = 0x2000` saturation). Static `Red` vs `IR` slot assignment between `CH2` (`+0x274` / `0x100ace30`) and `CH3` (`+0x4c8` / `0x100ad47c`) remains mux-config-bounded.
- **`0x605c0` SpO₂ pipeline** (sole BL caller `0x58b22`):
  - `0x60960` zero-order-holds `25`-sample (`1 s @ 25 Hz`) blocks `4×` into `100` samples (`0x190` B); `0x65638` populates AC/DC structs and sets status flags `[r5+4]=0x20`, `[r5+3]=0x80`, or `[r5+2]=0x10`.
  - Ratio (`0x6073e..0x6074e`): `R = (|AC_1| * DC_0) / (|AC_0| * DC_1)`; Beer-Lambert line (`0x6082c..0x60834`): **`SpO2 = 110.6 - 18.9 * R`** (`0x42dd4a09`, `0x4197322d`).
  - **Mutual exclusion (`0x60752..0x60812`)**: checks `[r4+0x4c4]`, `[r4+0x718]`, and saturation counters `[r4+0x490, 0x492, 0x6e4, 0x6e6]`, setting `[r5+1]=0x04` and hold counter `[r2]=4`; motion `> 0.03g` (`0x60890`) sets `[r5+0]=0x08`, then **`0x60800..0x60794` zeroes `[r5+0]` whenever `[r5+1] != 0`** (`0x04` supersedes `0x08`).
  - **Fallback `98%` (`0x62`)** at `0x60814..0x6085a`: emitted when `[r6] == 0` OR `s0 == 0` (zero rolling AC) **with status `0` if still** — genuine `98%` readings remain indistinguishable on the wire and **must be preserved**.
  - **Sentinels (`0x60842..0x60864`, `0x5fb3c`)**: `<= 69 → 1`, `101..103 → 2`, `>= 104 → 3`; `0x5fb3c` scales by `2^r0` and clamps `[0, 255]`.
- **Correction/clarification**: `0x100ae914` (`[30.0, 210.0]` bpm clamp on `0x71bc8`, gated on `*0x100ae918 > 24`, `0x6401a..0x6410c`) is **heart-rate tracking, NOT a SpO₂ validity range**.

## 5. P1 — Firmware Blocker & Authorized Read-Only `0x54` / `0x97` Capture Procedure
- **Firmware `50.43.1.0` / `50.44.1.0`**: Blocked (no further identical filesystem searches). Local `live-optical-r20_20261211_232605.log` confirms a `50.44.1.0` session marker, containing only `0x91` (`1`) and `0x6C` (`2`) `command_tx` frames and **`0`** `0x54`/`0x97` exchanges.
- **Read-only capture procedure** (no ACK/pointer/NVM writes, no auth bypass; uses `whoop/constants.py`, `whoop/packets.py`, `BandCommandResult.swift`):
  1. Connect authenticated band over `fd4b0003` command characteristic.
  2. Emit **`GET_BODY_LOCATION_AND_STATUS` (`0x54`, empty body)** across 3 labeled states (`on_wrist`, `off_wrist` on desk >30s, `bicep` if used), recording raw `0x24` reply bytes and checking `body[0]` (revision) and `body[3]` (`locationRaw`).
  3. Emit **`GET_BATTERY_PACK_INFO` (`0x97`, empty body)** across 4 labeled states (`detached`, `attached_charging`, `attached_full`, `attached_discharging`), comparing `u16le body[24..26]` (`chargeRaw`), `body[26]` (`packTypeRaw`), and `body[27]` (`statusRaw`) against concurrent `0x6D` Puffin events and `HELLO` battery %.
  4. Keep raw captures local; commit only schema-verified parity tests.

## 6. P2 — General Sport-ID Producer (Closed as Externally Blocked)
- No new local inference evidence exists for the original 45-sport producer (imported plist `strap.whoop.import.workouts.v1`, `227` workouts, carries `'Activity name'` with no `sport_id`). Repeated binary scanning is **closed as externally blocked**; activity engineering continues on STRAP's independent TITAN classifier (PR #723).

## 7. Validation & Remaining Blockers
- `py_compile` (`whoop/research_r26_morphology.py`, `tests/test_re_v4_deep.py`): **PASS** (`exit=0`).
- `pytest` (RE V4, RE V3, RE Lab V2, packets, `data_range`, records, v26 anchor/cross-decoder/pulse, `ble_replay`, `device_control`, `archive_accountability`, firmware motion/sleepflag, v18 padding/writer): **`201 passed, 3 xfailed, 87 subtests passed`** (`10.79s`, `exit=0`).
- `python scripts/check_algorithm_freeze.py --base origin/main`: **PASS** (`Algorithm Regression Guard (schema 2): 16 protected regression tests present.`).
- Secret/identifier leak scan across all 6 PR files: **0 matches**.
- Native Swift/iOS XCTest: **not run on Windows** (verify in GitHub Actions macOS CI).
- **Remaining blockers**: `50.43.1.0`/`50.44.1.0` binaries; live `0x54`/`0x97` captures; `MAX86176` `Red`/`IR` slot mux proof (`ch=1` vs `ch=2`); dynamic `v0/v1/v2` trace; unseen multi-subject R26 dataset; macOS CI & PR #693 merge reconciliation.
