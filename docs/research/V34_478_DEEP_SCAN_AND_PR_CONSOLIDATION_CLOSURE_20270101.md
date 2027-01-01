# V34 — Deep VFP Scan of Unclassified `>64 B` Functions & Live `#774`–`#804` Consolidation Closure (`2027-01-01`)

> **Scope & Safety:** Authorized read-only closure audit of `maverick-50.41.1.0.bin` (`base 0x49000`) plus live GitHub mergeability snapshot across open PRs `#774`–`#804`. **Zero proprietary weights, SDK code, security/crypto internals, BLE/NFC internals, personal sensor rows, device IDs, or timestamps are exported.** Binary equivalence with `50.44.1.0` is NOT assumed. Protected algorithms (`docs/ALGORITHM_FREEZE.md`) are untouched.

## 1. Exhaustive VFP-Density & Size Screen of Unclassified `>64 B` Unreachable Functions

Re-scanned the V33 `UNCLASSIFIED_GT_64B` bucket (`478` fns under V33's `LDR`/`LDR.W` filter; **`484` fns** under V34's stricter `LDR`-only filter — `6` functions carrying only Thumb-2 `F8DF` strings were included conservatively):

- **HeartKey SDK (`0x0e2000..0x0e9500`):** `108` functions (`ALREADY_KNOWN` / PR `#804`; plus tail `0x0e9acc..0x0e9f18`).
- **`libm` / compiler (`0x0f0000..0x0fa000`):** `9` functions (`atan`/`cos`/`sin`/`exp` Taylor helpers).
- **Remaining non-HeartKey, non-`libm`:** `367` functions — ranked by VFP instruction count and byte size; top hits individually disassembled and deduplicated against `origin/main`:

| VA | Size | VFP insns | Classification | Closest Prior Reference / Evidence |
| --- | ---: | ---: | --- | --- |
| `0x04ba10` | `664 B` | `0` | **`KNOWN`** | `R20_WRITER_ROUTE_CONSUMER_PARITY_20261213.md` (`f:0x2a10`, `"Populate Ch4 with Ambient data"`, caller `0x09856c`) |
| `0x0ed504` | `956 B` | `89` | `KNOWN_LIBRARY` | CMSIS-DSP `arm_fir_f32` (8-tap unrolled loop) |
| `0x0801cc` / `0x080134` | `440 B` / `152 B` | `28` / `17` | `TRIAGED_ECG_HELPER` | Called from `ecg_control_ao.c` (`0x0c3038`/`0x0c30ca`); `{500, 1000, 5000, 10000}` / `65536` scaling |
| `0x04f2a4` | `316 B` | `27` | `NON_PHYSIOLOGICAL` | `7×32` byte lookup-table copy (`tbb`) |
| `0x0c007c` | `152 B` | `21` | `NON_PHYSIOLOGICAL` | Sample-rate-scaled `u8` quantizer (`{125, 250, 375, 500} → 0..255`) |
| `0x0bffcc` | `176 B` | `17` | `NON_PHYSIOLOGICAL` | 4-bit hardware voltage/regulator trim (`0.465..1.065`, step `0.04`, center `0.745`, `cmd 0x7d`) |
| `0x05c4c4` | `108 B` | `14` | `KNOWN` | `LC709205F` deci-Kelvin → °C converter (`x/10 − 273.15`, clamped `[-30, +80] °C`) |
| `0x0c4c40` / `0x0c630c` | `160 B` / `176 B` | `8` / `9` | `NON_PHYSIOLOGICAL` | ASCII `atof` float parsers (`ctype` table `0x001e6c3d`, `PCONF`) |

**Reproducible negative result:** Zero hidden respiratory, sleep-staging, HRV, or undocumented physiological estimation algorithms were found among the remaining non-HeartKey, non-`libm`, non-excluded `>64 B` functions.

## 2. Live PR `#774`–`#804` Consolidation Matrix

- **Open PRs audited:** `31` (`#774`–`#804`).
- **Mergeability:** **`31 / 31` `MERGEABLE`** (`0` conflicts).
- **Overlapping files (`5`, none introduced by V26–V33):**
  - `ios/Strap/Analysis/DataQuality.swift`: `#775, #776, #792`
  - `ios/Strap/Protocol/V18Record.swift`: `#780, #784`
  - `ios/StrapTests/V18WireSnapshotTests.swift`: `#775, #776, #780, #784`
  - `tests/test_r18_diagnostic_quality.py`: `#774, #776, #777, #778, #780, #781, #782, #783`
  - `whoop/accuracy/quality.py`: `#774, #776, #777`

## 3. Remaining Non-Duplicate Action Items & External Blockers
- **Merge / iOS wiring (no new research needed):**
  - PR `#792` (`81cf0cd7`) already integrates `sq × b5`, `b0`, `inner[24].b7`, `strapFitNonzero (1..3)`, and `HR == 0` dropout reasons into `DataQuality.swift` (consumed by `DataQualityView` and `MoreDetailViews`).
  - PR `#793` (`4ae8c66a`) provides `HRVQualityProvenance.swift` (awaiting view wiring once a macOS `xcodebuild`/`XCTest` runner is available).
  - PR `#776` (`fe66c0f8`) provides Python `stress_provenance.py` (`model_version=1` EMA / `hr_only_rr>=20` motion-filter provenance).
  - PR `#779` (`258277d4`) fixes `NativeSensorSnapshot.stepCadenceSPM` (`12,000 / raw`).
  - PR `#795` (`9ccadda6`) fixes the flaky `TestStaleAsyncCallbacks` CI race.
- **External blockers:** `50.43.1.0`/`50.44.1.0` firmware binaries absent locally; proprietary HeartKey `0x0e2d94` scale/units (all `44` local `50.44.1.0` frames carry `0xFFFF`); no clinical ECG/PSG ground truth; physical Red/IR LED slot mux (`MEAS2_LEDB == MEAS3_LEDB == 0x6a`); no local macOS `xcodebuild`/`XCTest` runner.
