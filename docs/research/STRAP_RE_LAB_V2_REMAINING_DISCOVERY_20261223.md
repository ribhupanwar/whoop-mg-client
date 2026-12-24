# STRAP Reverse Engineering Lab V2 — Remaining Discovery Report

Date: 2026-12-23  
Base: `origin/main` @ `8d8d5ca27d97efe99cdff2b2f625f5ff41b9d7f7`  
Scope: **Research-only remaining discovery** — strictly deduplicated against prior merged firmware/IPA/APK research and open drafts `#703`–`#715`. No production decoder, physiological algorithm, BLE command, pointer/ACK, firmware, or model-weight changes. Zero raw sensor rows, device identifiers, tokens, or proprietary weights committed.

## 1. Pinned Artifacts & Upstream References

| Artifact / Repo | Version / Commit | Size (bytes) | SHA-256 / Status |
|---|---|---:|---|
| `maverick-50.41.1.0.bin` | `50.41.1.0` (expanded reference) | `1,734,960` | `74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80` |
| `maverick-50.41.1.0.zbin` | `50.41.1.0` (compressed reference) | `1,152,584` | `1eddf82b2f97d28cad36baf494eae250130e2bd0fe54a538fca68593f8ff0c04` |
| `50.44.1.0` firmware image | `50.44.1.0` | — | **BLOCKED (unavailable locally)** |
| `WHOOP 5.83.0` (`Payload/Whoop.app/Whoop`) | `5.83.0` (build `805928`, ARM64 Mach-O) | `218,610,240` | `c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e` |
| `history.sqlite` (read-only immutable) | `50.44.1.0` checkpoint | `2,260,127` rows (`35.51` d) | Local only (not committed) |
| `LeonardSEO/wearable5.0` | `dd60744ef9af` | — | GitHub API verified |
| `OpenStrap/protocol` | `49bc6535aa88` | — | GitHub API verified (`PR #113`) |
| `eugenehp/whoop-rs` | `5cd06bc28c57` | — | GitHub API verified |
| `ryanbr/noop` | `2a1de7609843` | — | GitHub API verified |

*(Note: open draft PR #713 (`docs/research/STRAP_FINAL_EVIDENCE_20261223.md`) is not present on `origin/main`.)*

---

## 2. Targeted Investigation Findings

### Item 1 — `50.44.1.0` Firmware Artifact Diff (**BLOCKED**)
- **Evidence**: Searched `C:\STRAP-MCP`, `C:\Users\ribhu\Downloads`, and drives `D:`–`G:` (depth 3). Neither `50.44.1.0` nor `50.43.1.0` firmware binaries exist locally; STRAP-PC MCP is not connected in this environment. Only `50.41.1.0` `.bin`/`.zbin` above are present.
- **Interpretation**: Binary producer diffs between `50.41.1.0` and `50.44.1.0` cannot be performed offline here.
- **Counter-evidence**: `history_sync_checkpoint` in the local archive reports `firmware_revision = '50.44.1.0'`, confirming target firmware identity on the band, not binary availability.
- **Confidence**: High (for local absence). **Remaining limitation**: Requires owner-authorized `50.44.1.0` image to diff `0x605c0..0x6086c`, `0x69130..0x694d0`, and `0x4f294` serializer.

### Item 2 — R18 Status/Optical Diagnostics & R26 Morphology Semantics (**NEW on R26 + SpO₂ pipeline**)
Strictly deduplicated against `FIRMWARE_R18_SLEEPFLAG_AND_STATUS_SOURCE_20261215.md` (`SLEEPFLAG` 0/1/2/3, inner 28..31 status scalar), `R18_FIRMWARE_WRITER_EVIDENCE_20261213.md`, `R18_OXYGEN_WRITER_PROVENANCE_20261213.md` (mask bits `0x04/0x08/0x10/0x20/0x80`), and `R26_MORPHOLOGY_STRUCTURAL_SPLIT_20261213.md` (which left `0x69130` and the 25-point vector unresolved).

1. **R26 Morphology Assessment (`0x691e4..0x693cc`) & Reconstruction MSE Gate (`0x69130..0x691e0`, `0x7d128`, `0x7cd44`) — NEW**
   - **Artifact / Version**: `maverick-50.41.1.0.bin` (`74b52a33...1e80`), Thumb-2 disassembly (file offsets).
   - **Instruction evidence**:
     - Ring writer `0x693d8..0x694cc`: shifts 75 previous `u32` samples (`memmove(0x100d0000, 0x100d0064, 0x12c)`) and appends 25 samples strided 8 B from `r6+0x1dc` (`0x6940e`), forming a 100-sample (4 s @ 25 Hz) sliding buffer; stores anchor `*(u32*)(r6+0x1dc)` at `ring+0x7f0` and 24 saturated `int16` diffs from `r7+0x20` (`0x69476..0x694a6`), then calls `0x691e4` (`0x694be`) and stores its return byte at `ring+0x82b` (`inner[74]`).
     - Hysteresis & skip gates (`0x6920e..0x6925c`): if `*(u16*)(r5+0x0a) > 19` (`cmp #0x13`), latches `*(u8*)(r5+0x08)=1` and returns `1`; once `*(u16*)(r5+0x0c) > 39` (`cmp #0x27`), sets `*(u16*)(r5+0x06)=40`, `*(u8*)(r5+0x09)=1`, `*(u8*)(r5+0x04)=1`, clears `+0x0a/+0x0c` (`0x69398..0x693b6`). Motion skip triggers when `*(f32*)(r7+0x18) > 0.03f` (`[0x693d0]=0x3cf5c28f`) **or** `*(u8*)(r7+0x208) == 1`. Also `arg2` (`r4`) is inverted (`0x69238: eor r4, r4, #1`). Requires `r7 >= 20`, `r6 >= 120`, `(r6>>2)-29 != 1` (`0x69244..0x6925c`).
     - 25-point endpoint-detrended beat (`0x69260..0x6936c`): clamps `r7=(r7>>2)-4` and `r6` to `<=99`, steps each back by 1 sample if its predecessor is strictly larger, requires `r6 < r7`, resamples `[r6, r7]` across `24.0f` equal steps (`i = 0..24`) with linear interpolation (`0xabb90`/`0xabc8c` floor/ceil helpers), subtracts baseline `sl[r6]` and linear secant `(sl[r7]-sl[r6])*i/24.0f`, rounds via `0xabdc8`, stores `int32` vector into `sb[0..24]`.
     - Peak-normalized autoencoder MSE gate (`0x69130..0x691e0`): divides `vec[0..24]` by `max(0, max_j vec[j])`; invokes `0x7d128(x, x_hat)` (symmetric 1D conv encoder/decoder via `0x7ce9c` with `1→8→16`, activations `0x7ce20`/`0x7ccfc`, and two transposed/decoder calls `0x7ce4c` `16→8→1`; **no weights extracted**); invokes `0x7cd44(x, x_hat, 25)` which computes exact `MSE = sum((x_i - x_hat_i)^2) / 25.0f`; returns **`1` iff `MSE < 0.0005f`** (`[0x691e0]=0x3a03126f`).
     - **Subtle firmware quirk (`0x6919a..0x691ba, 0x691d6`)**: accumulates `u32` truncated values (`vcvt.u32.f32 s15, s15` inside the loop) across `sp[0..24]`. Whenever `max_j vec[j] <= 0`, `sp` stays all `0.0f`, integer sum is `0`, and `0x691d6` returns **`1`**, bypassing MSE rejection!
   - **Interpretation**: R26 byte 74 (`morphology_pass`) is NOT a generic waveform-integrity flag or clinical beat quality grade — it is a 20/40 hysteresis state output driven by a tiny on-band 1D conv autoencoder reconstruction MSE `< 0.0005` on a peak-normalized, secant-detrended 25-point beat.
   - **Counter-evidence**: Does not verify the physical channel identity feeding `r6+0x1dc` on `50.44.1.0` nor inspect model weights/training distribution.
   - **Confidence**: High (instruction-exact on `50.41.1.0`). **Remaining limitations**: Exact emitter/detector mux feeding `r6+0x1dc`, exact `0x7ce9c`/`0x7ce4c` kernel semantics, and `50.44.1.0` parity remain open.

2. **Emitter / Detector Identity & Remaining R18 Status-Scalar Reaching Defs**
   - **Artifact / Version**: `maverick-50.41.1.0.bin` (`74b52a33...1e80`), diagnostic format strings.
   - **Evidence**:
     - `0xd6209`/`0xd6284`/`0xd6332`: **`CH1 = Green`, `CH2/CH3 = Red/IR`** (`"set green (CH1) to 42 mA total... Red/IR (CH2/3)..."`).
     - `0xd5af2`/`0xd5b91` and `0x168279`/`0x1682bb`: `PD A`/`PD B` per-channel debug and `e<n>pa<m>`/`e<n>pb<m>` photodiode-to-TIA A/B (1–4) mux identifiers.
     - `0xd5844`: `"did not generate a valid SPO2 during first 3 hours, going to high-freq SPO2 mode"`.
   - **Remaining limitations**: Exact static link mapping `0x100ace30` vs `0x100ad47c` (the two 400-float ring buffers inside `0x60646..0x60696`) to Red vs IR LED, and the RAM producer of `0x100ae914` (`0x64514`, inner byte 29 scalar) remain unresolved (no RAM xref coverage offline without full firmware RAM init trace).

---

### Item 3 — SpO₂ Ambiguous `98` (`0x62`), Flag Mutual Exclusion & Sideband Audit (**NEW**)
- **Firmware evidence (`50.41.1.0`, `74b52a33...1e80`)**:
  - `0x6062c..0x6069a`, `0x60960`, `0x61a38`, `0x65638`: `0x60960` applies filter stages `0x652a8`, `0x652d8`, `0x65278` to two 100-sample arrays (`r4+0x274` and `r4+0x4c8`) producing AC/DC buffers; `0x61a38` maintains two 4-slot × 100-float shift buffers (`0x100ace30`, `0x100ad47c`) tracking `max |Δx|` (`+0x640`), count (`+0x644`), and ready flag (`+0x648` when count `> 3`); `0x6073a..0x6074e` computes ratio-of-ratios `s16 = (|s0| * [r6+8]) / (|[r6]| * [r6+0xc])` (guarding zero divisors to `s16 = 0` at `0x6086a`).
  - `0x6082c..0x6085a`: computes `110.6446 - 18.8995 * s16` (`[0x60898]=0x42dd4a09`, `[0x60894]=0x4197322d`), rounds (`0xabdc8`), quantizes with `shift=0` (`0x5fb3c`: `u8(clamp(s0 * (1<<r0), 0, 255))`), clamps `<=69→1`, `101..103→2`, `>=104→3`. Zero-term fallback `0x6085a` writes `0x62` (`98`) when `[r6] == 0.0` or `s0 == 0.0`. Flag override `0x60796..0x607bc` ORs `[r5+0..4]`; if nonzero, **replaces `r4` (including fallback `98`)** with the flag mask.
  - **NEW Mutual-exclusion & hold-counter state machine (`0x60752..0x60812`)**: When `r4+0x4c4 != 0`, `r4+0x718 != 0`, or `(r4+0x490|r4+0x492|r4+0x6e4|r4+0x6e6) != 0`, `[r5+1]` is set to `0x04`. If `s17 > 0.03f`, `0x607fc` sets `[r5+0] = 0x08`, **but `0x60800..0x60804 → 0x6078e..0x60794` unconditionally clears `[r5+0]` (`0x08`) to `0` and resets hold counter `*0x100ace2c = 4`**. When those flags clear, hold decrements by 1 per call while keeping `0x04` asserted. Thus `0x04` and `0x08` are strictly mutually exclusive (`0x0c` unreachable).
- **Empirical sideband audit (`history.sqlite`, read-only immutable, `2,260,127` rows, `50.44.1.0` checkpoint)**:
  - Kind counts: `absent = 2,241,498`, `pct = 10,427`, `saturated = 4,630`, `diagnostic = 3,572`.
  - **Mutual-exclusion confirmation**: across all `8,202` diagnostic + saturated bytes, `has_0x04 = 197`, `has_0x08 = 1,690`, **`has_BOTH_0x04_and_0x08 = 0`** (`0x0c` combinations: `[]`).
  - Histogram upper tail (`95..100`): `95: 1,291`, `96: 995`, `97: 852`, **`98: 528` (`5.06%` of `pct`)**, `99: 294`, `100: 150`. No spike at `98`.
  - Sideband comparison (`pct` buckets):

| Bucket | `n` | `iso` | `same_prev` | `jump>3` | `pSNR A/B` med (`unavail`) | `sq` med | `accel` med | `d>=4` vs burst med (`gap<=120s`, `>=5`) |
|---|---:|---:|---:|---:|---|---:|---:|---:|
| `70_89` | `734` | `164` (`22.3%`) | `237` | `28` | `31 / 32` (`6`) | `-5.262` | `0.007` | — |
| `90_94` | `5,583` | `567` (`10.2%`) | `3,586` | `18` | `36 / 36` (`9`) | `-5.267` | `0.007` | — |
| `95_97` | `3,138` | `321` (`10.2%`) | `2,034` | `7` | `37 / 37` (`2`) | `-5.265` | `0.006` | `95: 1.25%`, `96: 2.23%`, `97: 2.12%` |
| **`98`** | **`528`** | **`56` (`10.6%`)** | **`323` (`61.2%`)** | **`2`** | **`38 / 38` (`0`)** | **`-5.262`** | **`0.006`** | **`22/521 (4.22%)`** |
| `99_100` | `444` | `66` (`14.9%`) | `257` | `1` | `36 / 35` (`0`) | `-5.258` | `0.007` | `99: 19/286 (6.64%)` |

- **Counter-evidence & Interpretation**: The `98` tail `d >= 4` (`4.22%`) rises monotonically between `97` (`2.12%`) and `99` (`6.64%`), matching an ordinary upper-tail distribution with the highest median pSNR (`38/38`) and zero unavailable pSNR rows. No excess fallback spike is detectable in this archive. Nevertheless, because `0x6085a` writes literal `98` with all flags clear, any single wire byte `98` remains **ambiguous without paired raw AC/DC zero-state evidence** (`photodiodeMeanA/B` and `opticalStatusWords` are not stored in `history_sample.payload`).
- **Confidence**: High (firmware behavior & empirical `0x04`/`0x08` exclusivity); Low (for separating individual `98` fallbacks vs true `98%` estimates). **Never invent calibration coefficients.**

---

### Item 4 — IPA `5.83.0` Exercise-Model Call Chain Completion (**NO weights extracted**)
Already established (NOT re-claimed): `50 Hz` grid, 4th-order Butterworth, Madgwick/Mahony gravity subtraction, 8 wrist presets with polar/axial sign negation (`CP03`–`CP06`), `100×9` / `300×11` shapes, `vDSP_mmul` centroid max-cosine, `__unsupported_activity_class_` skip (`PHASE_45_56`), NMS IoU, live-to-final match, hybrid cardinality (`CP03`).

**Newly verified instruction evidence (`Whoop` `5.83.0`, `c2c49c27...1d31e`, ARM64 Mach-O)**:
- **`EX_CALLER_HEAD` + `EX_9CH_PACK` (`0x106ac03bc..0x106ac0564`)**: Requires three equal Swift arrays of **exact length `0x64` (100)**. Allocates `0x384` (900) `Float32` buffer (`0xe10` B, row stride `0x24` = 36 B). Exact slot write order per sample:
  - Slots `0..2`: `v0.xyz` (`x0` input vector),
  - Slots `3..5`: `v2.xyz` (`x1` input vector),
  - Slot `6`: `sqrt(v0.x^2 + v0.y^2 + v0.z^2)`,
  - Slot `7`: `sqrt(v2.x^2 + v2.y^2 + v2.z^2)`,
  - Slot `8`: `v0.x*v1.x + v0.y*v1.y + v0.z*v1.z` (`fmul + faddp + fadd`, `x0 · x2` projection).
  - Second direct caller `0x106ac05d0..0x106ac0638` enforces pre-packed length `0x384` (900) and invokes `0x106ac0640` directly.
- **`EX_CENTROID_AGG` (`0x106ac0bc0..0x106ac0cfc`)**: Initializes per-class scores to `-inf` (`0xFF800000`), iterates per-class centroid index lists, calls `0x106a798ac` (resolving prefix string at `0x109f76bb0` — already cataloged in `PHASE_45_56`), skips matching placeholders, takes `max` (`fcmp s9, s0; fcsel s9, s0, s9, mi`).
- **`REP_11CH_LOOP` (`0x106ac2080..0x106ac214c`)**: Row-wise `(x[c] - mean[c]) / std[c]` using separate mean (`x26`) and std (`x27`) buffers across `x20` channels, enforces `row.count >= 11` (`0xb`), copies 11 `Float32` values into stride-`0x2c` (44 B) output rows.
- **Confidence**: High (instruction-exact). **Remaining limitations**: Exact caller binding confirming whether `x0/x1/x2` are userAccel/rotRate/gravity (rather than swapped), window hop/stride scheduler upstream of `0x106ac03bc`, and runtime MG wrist-preset selection remain unresolved.

---

### Item 5 — General Sport Prediction Consumers & Taxonomy Boundary (Consolidated, Deduplicated)
Consolidating verified prior artifacts (`IPA_583_ACTIVITY_PIPELINE_20261214.md`, `V59`, `V60`, `V63`, `V64`, `V81-V85`, `PHASE_45_56`, `CP03`–`CP06`) with zero re-claiming:
- **Local inference**: `V2DetectionCoreML` (`0x106ac0640`, `0x106ac1f2c`) executes **only** Strength Trainer exercise embedding (`245` strings) and rep detection/phase (`206` strings). These are separate ordinal namespaces, NOT a general `45`-sport classifier.
- **Local postprocessing**: `MotionTrackingOrchestrator`, `MotionEngineEventHandler`, NMS IoU (`0x106aa0438`), live-to-final matching (`0x106a81ab4`), hybrid cardinality (`0x106a9fe7c`), and `WhoopAI`/feature-flag/sync enum cases (`autoActivityRecs`, `saveWADActivity`, `startGhostActivity`). Former `0x1094665b8` loader lead was retired (`AVAudioPlayer`, `CP06`).
- **Backend / DTO boundary**: `Whoop.NewWorkoutDTO`, `WhoopHome.ActivityDetectedModel` (`FUN_107f4899c`/`FUN_107f48388` keyed `Codable` storing `sportId` as `Int`), `WhoopDesignModels.PillarActivityModel`, `WhoopActivities.PostActivityData`, and `GetSportsListRequest` are serialization/consumer boundaries.
- **Confidence**: High for the separation above; **Low/Unresolved** for locating the actual general `45`-sport inference runtime (negative local evidence is consistent with cloud/backend inference, not proof of absence of obfuscated/dynamic paths).

---

### Item 6 — Read-Only Archive Retention vs `wearable5.0` §17
Strictly read-only comparison (**no** `SET_READ_POINTER`, **no** speculative `HISTORICAL_DATA_RESULT` ACK, **no** firmware writes).

| Aspect | `wearable5.0@dd60744e` §17 (`50.43.2.0` / `50.44.1.0`) | Local STRAP `history.sqlite` (read-only, `50.44.1.0` checkpoint) |
|---|---|---|
| Ring / Retention | `0x1FFFF` ring (~3 weeks @ 245 pages/h; less with raw capture); `20` days / `1,778,209` records re-read at `133x` realtime after moving `trim` backward | `history_sample`: `2,260,127` rows spanning `35.51` d (`1794848997..1797917372`) |
| Pointer vs `trim` | `SET_READ_POINTER` (33) moves `read_page` & reports time, but serving follows `trim`; on `50.44.1.0`, first transfer after trim move returns empty, second `fetch --resume` serves from moved trim | Not tested (read-only). `history_sync_checkpoint`: `acknowledged_records = 40,870`, `last_record_index = 3,297,718`, `sequence_gaps = 0`, `corrupt_frames = 0`, `missing_packets = 0` |
| Revision & Sequence Evidence | Whole-ring replay covers historical chunks | `revision_evidence` (`provenance=runtime`): `R20 = 197` (`1.94` d), `R21 = 197` (`1.94` d), `R26 = 26,554` (`12.91` d). `history_sequence_evidence`: `478,132` rows (`478,129` distinct sequences, `3` duplicates, `8.75` d, `seq 2792154..3300954`) |
| Replay Metadata & Gaps | Unrestored trim causes official app to re-sync forward; WHOOP API did not rescore re-sent day | `history_meta`: `raw-replay-v1 = 2,674`, `raw-rev-replay-v1 = 1,646`. `history_burst_receipt`: `1` row, `recovery_pending = 1`, `epoch = 4`, `frameDigests = 93`, `gaps_len = 50` (25 indices `3300915..3300939` paired with bounds), `unboundedGaps = false` |

- **Confidence**: High (exact table counts & §17 comparison). **Remaining limitation**: Local archive spans `35.51` d because of accumulated syncs, NOT proof of a single `35.51`-day strap ring; no write-path tests performed.

---

### Item 7 — Public Protocol Schema Reconciliation & Synthetic Parity Fixtures
Comparing `OpenStrap/protocol@49bc6535`, `whoop-rs@5cd06bc2`, and STRAP's unmodified Python/Swift decoders:

| Contract | External Spec | STRAP Current Implementation | Status / Fixture |
|---|---|---|---|
| `GET_BODY_LOCATION_AND_STATUS` (`0x54`) | `whoop-rs responses.rs:295-308`: WHOOP 5 reply `[1, 0, 255, on_body]` boolean (`0\|1`), requires `body[0]==1` | `whoop/packets.py:437-439`: labels `body[3]` as `location_raw`, no `body[0]==1` or `0\|1` check | **Mismatch pinned** in `tests/test_re_lab_v2_parity.py` |
| `GET_DATA_RANGE` (`0x22`) | `whoop-rs responses.rs:115-141`: rejects `body[0]!=1`, warns `[1]+64*0` is timeout/failure, notes `at(7)` derived `15*(adj_D+cap-adj_C)` | `whoop/data_range.py:51-105`, `DataRangeResponse.swift:46-86`: no `body[0]==1` guard; maps `at(7)` to `free_records` (`is_empty` safely returns `True` on zeros) | **Mismatch pinned** in `tests/test_re_lab_v2_parity.py` |
| `Type 40` (`0x28`) live HR/RR | `whoop-rs live.rs:135-167`: frame offsets `10/16/17/18` (= inner `2/8/9/10` matching STRAP!), **but claims `1/1024 s` ticks** + skips `raw==0` | `whoop/packets.py:116-118`, `LiveHeartRateState.swift:73-74`: **direct `ms`** (`200..3000` range gate implicitly skips `raw==0`) | **Unresolved conflict (~2.34%)** pinned; requires paired live Type-40 vs `0x2A37`/V18 capture |
| `GET_BATTERY_PACK_INFO` (`0x97`) | `whoop-rs responses.rs:219-245`: `charge_raw: u16le` at `body[24..26]` | `whoop/packets.py:440-445`: skips `body[24..26]`, reads `pack_type_raw=body[26]`, `status_raw=body[27]` | **Gap pinned** in `tests/test_re_lab_v2_parity.py` |
| `V18` invalid HR, padding, temp sentinels | `OpenStrap openstrap_gen5_records.dart:544-617`: drops invalid HR to `0` (matches STRAP), omits `rr_padding_valid`, omits `tempAux1/2` sentinel drop, rounds accel before bounds, labels `inner[30:32]` `rrPacked` | `whoop/records.py:548-634`: preserves `rr_padding_valid`, drops `(-32768, 32767, 0)` temps, bounds-checks before rounding, treats `inner[30:32]` as auxiliary status word | **Reconciled** (STRAP stricter) |
| `V22` tag-6 & `V26` anchor | `OpenStrap openstrap_gen5_records.dart:1781-1796`: leaves `inner[168..176]` opaque | `whoop/records.py:737-745, 1241-1254`: validates `upper12` anchor sign extension; parses tag-6 X/Y/Z zero crossings + suffix | **Reconciled** (STRAP more complete) |
| `HISTORY_END` (`0x31` sub `2`) | `whoop-rs responses.rs:156-162`: copy 8-byte ack block verbatim (`[21..29]` frame = `[13..21]` inner) | `whoop/packets.py:331-333`: copies `bytes(inner[13:21])` verbatim | **Matches** |

Fixtures: [re_lab_v2_parity_fixtures.json](../../tools/research/re_lab_v2_parity_fixtures.json)  
Regression test: [test_re_lab_v2_parity.py](../../tests/test_re_lab_v2_parity.py)

## 3. Production Impact & Limitations
- Zero production files modified (`whoop/`, `ios/`, `scripts/` untouched).
- Remaining open blockers: owner-authorized `50.44.1.0` binary image; Red/IR buffer assignment for `0x100ace30`/`0x100ad47c`; RAM producer of `0x100ae914`; live paired Type-40 vs `0x2A37`/V18 capture resolving ms vs `1/1024 s` RR units; caller-level binding of `x0/x1/x2` and upstream window hop for `0x106ac03bc`; general 45-sport classifier runtime location.
