# V18 Full 112-Byte Archive Census & Ghidra Rev11/Rev20 Proof

**Date:** 2026-12-12  
**Branch / PR:** `research/v18-direct-zip-relationships-20261211` (PR `#571`, building on `116d5834`)  
**Tool:** `tools/v18_relationship_audit.py` (read-only direct ZIP stream audit; independent Gen5 CRC-16 + CRC-32 validation; no raw personal samples committed)  
**Cross-References:** Decrypted WHOOP `5.83.0` IPA (`CFBundleVersion = 805928`), Ghidra 12.2 (`WHOOP_5.83.0.rep`), PR `#591` (`integration/sensor-intelligence-v2-20261212`).

---

## 1. Full Retained Archive Corpus Coverage (Separate Archives)

| Metric | Archive 0 (`...18B4A51DCFCB.zip`, 455 MB) | Archive 1 (`...C64B63B01685.zip`, 414 MB) |
|---|---:|---:|
| `complete` | `true` | `true` |
| `capture_members` | 2,218 | 1,972 |
| `members_read` (non-empty) | 2,180 | 1,940 |
| `raw_chunks` | 2,434,227 | 2,329,003 |
| `wire_crc_verified` | 2,153,622 | 2,049,881 |
| `v18_occurrences` | **1,723,789** | **1,646,629** |
| `bad_wire_frames` / `dropped_wire_bytes` / `partial_wire_bytes` | **0 / 0 / 0** | **0 / 0 / 0** |

Combined across both archives: **3,370,418 independently CRC-verified V18 wire occurrences** with zero wire-integrity errors. Archives are reported separately and not deduplicated across files.

---

## 2. Complete V18 112-Byte Offset Classification (`0..111`)

### 2.1 All 34 Previously Unmapped Offsets — 100% Constant Across 3,370,418 Occurrences

| Inner Offset(s) | Width | Archive 0 (`1,723,789`) | Archive 1 (`1,646,629`) | Classification |
|---|---:|---|---|---|
| `13` | 1 B | `0x00` (100%) | `0x00` (100%) | **Constant-zero padding/reserved candidate** |
| `52` | 1 B | `0x00` (100%) | `0x00` (100%) | **Constant-zero padding/reserved candidate** |
| `57–60` | 4 B | `0x00` (100%) | `0x00` (100%) | **Constant-zero padding/reserved candidate** |
| `75–95` | 21 B | `0x00` (100%) | `0x00` (100%) | **Constant-zero padding/reserved candidate** |
| `96` | 1 B | **`0x01` (100%)** | **`0x01` (100%)** | **Constant non-zero opaque marker** (never `0x00`) |
| `102–104` | 3 B | `0x00` (100%) | `0x00` (100%) | **Constant-zero padding/reserved candidate** |
| `109–111` | 3 B | `0x00` (100%) | `0x00` (100%) | **Constant-zero padding/reserved candidate** |

**Key conclusion:** Zero variable bytes remain unmapped in the 112-byte V18 layout. Every byte that varied in 3,370,418 wire-verified occurrences is already retained in `V18Record.swift` + `V18AuxiliaryDiagnostics`. Constant-zero offsets remain opaque padding/reserved candidates (not proven permanently unused on future firmware).

### 2.2 Complete 0..111 Offset Map

| Inclusive Offsets | Classification | Known / Auxiliary Field | Observed Range / Constancy |
|---|---|---|---|
| `0–1` | Constant (header) | `type = 0x2F`, `revision = 0x12` (18) | Constant `0x2F`, `0x12` |
| `2` | Variable (header flags) | `flags` | `0x80` (99.85%), `0x82` (0.15%: 2,642 A0 / 2,605 A1); bit 7 = 100% |
| `3–6` | Variable (header) | `recordIndex` (`u32 LE`) | Variable across all 4 bytes |
| `7–10` | Variable (header) | `unix` (`u32 LE`) | Variable |
| `11–12` | Variable (header) | `subsecQ15` (`u16 LE`) | Variable (`off 12` bit 7 always 0) |
| `13` | Constant-zero (unmapped) | Opaque padding/reserved candidate | `0x00` in 3,370,418 / 3,370,418 |
| `14` | Variable (known) | `heartRate` (`u8`) | `0..150` |
| `15` | Variable (known) | `rrCount` (`u8`) | `0..4` |
| `16–23` | Variable (known) | 4 × `rrInterval` (`i16 LE`) | Variable |
| `24` | Variable (auxiliary) | `cardiacByte24` (opaque bitfield) | 35 distinct values; bit 6 = 35,985 A0 / 33,657 A1; bit 7 = 74,682 A0 / 72,204 A1 |
| `25` | Variable (known/aux) | `cardiacFlags` | Bit 0 matches `inner[73]` bit 0 exactly (396,531 A0 / 375,150 A1); bits 1–2 always 0 |
| `26–27` | Variable (auxiliary) | `packedCardiacStateWordRaw` (`u16 LE`) | Low 12 bits ~uniform; **bit 12 (`b27` bit 4) active** (127 A0 / 85 A1); bits 13–14 mirror `inner[73]` bits 4–5 (100%); **bit 15 (`b27` bit 7) active** (3,803 A0 / 3,612 A1) |
| `28` | Variable (known) | `hrQualityFlags` | Bits 0–3 ~uniform; bit 4 (`irSource`) = 19 A0 / 19 A1; bit 5 (`hold`) = 180 A0 / 180 A1; bit 6 = 35,983 A0 / 33,655 A1; **bit 7 strictly 0** (0 / 3,370,418) |
| `29` | Variable (known) | `heartRateAlt` (`u8`) | `0..150` |
| `30–31` | Constant-zero (auxiliary) | `packedRRRaw` (`u16 LE`) | `0x0000` in 3,370,418 / 3,370,418 |
| `32` | Variable (auxiliary) | `cardiacStatusRaw` (`u8`) | 236 distinct values `0..255` (`0xFF` dominant) |
| `33–36` | Variable (known) | `dynamicAccelG` (`f32 LE`) | Variable |
| `37–48` | Variable (known) | `gravityX/Y/Z` (3 × `f32 LE`) | Variable |
| `49–50` | Variable (known) | `stepCounter` (`u16 LE`) | Variable |
| `51` | Variable (known) | `stepCadence` (`u8`) | Variable |
| `52` | Constant-zero (unmapped) | Opaque padding/reserved candidate | `0x00` in 3,370,418 / 3,370,418 |
| `53–54` | Variable (auxiliary) | `alternateStepCounterRaw` (`u16 LE`) | Nonzero only when `inner[56] == 0x10` |
| `55` | Variable (known) | `activityClass` (`u8`) | Variable |
| `56` | Variable (auxiliary) | `stepOverrideRaw` (`u8`) | Strictly binary: `0x00` or `0x10` (0 other values in 3.37M) |
| `57–60` | Constant-zero (unmapped) | Opaque padding/reserved candidate | `0x00` in 3,370,418 / 3,370,418 |
| `61–66` | Variable (known) | `tempAux1C`, `tempAux2C`, `skinTempC` (3 × `i16 LE`) | Variable |
| `67–68` | Variable (known) | `statusWord` (slot 0, `u16 LE`) | Low 2 bits = `0` (100%); bits 2–3 = `0` (100%); **upper nibble nonzero: 1,136 A0 / 950 A1** |
| `69–70` | Const lo / Var hi | `statusWord1` (slot 1, `u16 LE`) | `off 69 = 0x01` (100%); bits 2–3 = `0` (100%); upper nibble = `0` (100%) |
| `71–72` | Variable (known) | `statusWord2` (slot 2, `u16 LE`) | Low 2 bits = `2` (100%); **bits 2–3 nonzero: 1,710,128 A0 / 1,633,409 A1**; upper nibble nonzero: 26 A0 / 22 A1 |
| `73` | Variable (known) | `sleepStateByte` (`u8`) | Bit 0 matches `off 25` bit 0; bit 1 = 0; bits 2–3 active; bits 4–5 match `off 27` bits 5–6 (100%); bits 6–7 strictly 0 |
| `74` | Variable (known) | `spo2CandidateRaw` (`u8`) | 53 distinct values; `70..100` in 7,369 A0 / 7,112 A1 (all with `off 97 == 0`) |
| `75–95` | Constant-zero (unmapped) | Opaque padding/reserved candidate | `0x00` in 3,370,418 / 3,370,418 |
| `96` | Constant-nonzero (unmapped) | Opaque constant marker | `0x01` in 3,370,418 / 3,370,418 |
| `97` | Variable (auxiliary) | Opaque optical/diagnostic byte | 158 distinct values (`0..177`); see Section 3 |
| `98–99` | Variable (auxiliary) | `photodiodeMeanBRaw`, `photodiodeMeanARaw` | 224 / 230 distinct values |
| `100–101` | Variable (known) | `psnrB`, `psnrA` (`i8` / raw `u8`) | `0x80` sentinel paired in 100% of sentinel occurrences |
| `102–104` | Constant-zero (unmapped) | Opaque padding/reserved candidate | `0x00` in 3,370,418 / 3,370,418 |
| `105–108` | Variable (known) | `signalQualityLogVariance` (`f32 LE`) | Variable |
| `109–111` | Constant-zero (unmapped) | Opaque padding/reserved candidate | `0x00` in 3,370,418 / 3,370,418 |

---

## 3. Cross-Field Relationship Proofs & Counterexamples

1. **`b27_b73_state` (`inner[27]` bits 5–6 vs `inner[73]` bits 4–5):**
   - Archive 0: `1,723,789 / 1,723,789` total (`776,978 / 776,978` active nonzero = **100.000%**).
   - Archive 1: `1,646,629 / 1,646,629` total (`752,894 / 752,894` active nonzero = **100.000%**).
2. **`b24_b28_bit6` (`inner[24]` bit 6 vs `inner[28]` bit 6):**
   - Archive 0: `35,983 / 35,985` active matches (**2 mismatches** where `b24` bit 6 is set and `b28` bit 6 is clear).
   - Archive 1: `33,655 / 33,657` active matches (**2 mismatches**).
   - **Conclusion:** Strongly correlated (~99.994%) but **not identical**; retain independently.
3. **`b32` (`cardiacStatusRaw`):**
   - `b32 == 255`: `808,146 / 982,038` (A0, 82.3%) and `778,258 / 940,920` (A1, 82.7%) have positive declared RR.
   - `b32 != 255`: `234,844 / 741,751` (A0, 31.7%) and `224,667 / 705,709` (A1, 31.8%) also have positive declared RR.
   - **Conclusion:** Not a binary RR-present flag.
4. **`b97` (opaque byte 97):**
   - Nonzero in `84,977` (A0) and `80,160` (A1) occurrences.
   - Counterexamples to pSNR-unavailable equivalence: `9,100` (A0) and `8,606` (A1) nonzero occurrences have **neither** pSNR byte equal to `0x80`.
   - Empirical mutual exclusion with SpO2 candidate % (`b74` in `70..100`): **`0 / 165,137`** nonzero `b97` occurrences have `b74` in `70..100`, whereas `7,369` (A0) and `7,112` (A1) `b97 == 0` occurrences do. Semantics remain unverified.
5. **Optical Status Words (`67–72`):**
   - Channel IDs `[0, 1, 2]` match in 100.000% of records.
   - Upper nibble (`0xF000`) activity occurs predominantly in **slot 0 (`statusWord`)**: `1,136` (A0) / `950` (A1) vs slot 2 (`statusWord2`): `26` (A0) / `22` (A1) and slot 1: `0 / 0`. Checking only `statusWord2` misses 97.8% of upper-nibble events. (No existing scoring gate altered.)
6. **Step Override (`56`, `53–54`, `49–50`):**
   - `inner[56] == 0x00`: `inner[53:55] == 0` in **100.000%** (`1,640,303` A0 / `1,603,816` A1).
   - `inner[56] == 0x10`: `inner[53:55] != 0` in `81,658 / 83,486` (A0) and `42,503 / 42,813` (A1).

---

## 4. Ghidra Proof: `0x101947ec8`, `0x101853278`, and `0x1019252f0`

Direct Swift nominal type metadata & field descriptor inspection of decrypted WHOOP `5.83.0` (`Whoop` Mach-O) establishes the exact revision:

- `FUN_101853278` slices `0x1a9 = 425` bytes and calls `FUN_101947ec8`.
- `FUN_101947ec8` throws error metadata at `0x10b54d540` -> nominal descriptor `0x10a978c98`:
  - **`WhoopPacket.RawDataPacketRev11.OpticalChannelDataParsingError`**
  - Parent struct `0x10a978c7c`: **`WhoopPacket.RawDataPacketRev11.OpticalChannelData`** (16 fields, **Gen4 Harvard**, 425 bytes = 25-byte header with **3 emitter slots** `ledASource/ledA`, `ledBSource/ledB`, `ledCSource/ledC` + `pdAMeasrmntPhaseAndPDSource/pdARange/pdAOffset` + `pdBMeasrmntPhaseAndPDSource/pdBRange/pdBOffset` + two 50-element `Int32` arrays parsed by `FUN_1019252f0` at input offsets **25** and **225**).
- By contrast, **`WhoopPacket.RawDataPacketRev20.OpticalChannelData`** (`0x10a978cec`, 14 fields, **Gen5**) has **2 emitter slots** (`ledASource/ledA`, `ledBSource/ledB`), giving a 22-byte header and 50-element `Int32` arrays at offsets **22** and **222** (422 bytes/block × 5 blocks + 4-byte R20 header + 1-byte padding = 2,128 bytes).
- **Physical verification (`live-optical-r20_20261211_232605.log`):** All 90 physical `0x2B` Rev 20 frames (13,500 samples, 0 invalid) match the 422-byte `RawDataPacketRev20` layout (`afePeripheral=4`, `collectionConfiguration=0`, `sampleRate=25 Hz`, Block 3 dark/ambient `driveA=0, driveB=0`, Block 0 & Block 4 driven). **Do NOT apply the Gen4 Rev 11 425-byte / 3-emitter parser to Gen5 Rev 20.**

---

## 5. Unsupported Revisions & PR #591 Overlap Audit

- **Unsupported revisions (`R9, R10, R11, R12, R19, R24, R25, R28`) & Type 51/52:**
  - In WHOOP `5.83.0` (`WhoopPacket`), the ONLY client-parsed `RawDataPacketRev*` structs are `Rev10` (Gen4), `Rev11` (Gen4), `Rev20` (Gen5 optical), and `Rev21` (Gen5 IMU). `R9, R12, R19, R24, R25, R28` have **zero** client parsers in `5.83.0` (uploaded opaque to cloud).
  - Physical captures `live-optical-r20_20261211_232605.log`, `firmware-imu-research.log`, and `missing-ecg-r16-r17_20261211_235120.log` contain 0 Type 51 (`0x33`) and 0 Type 52 (`0x34`) frames.
- **PR #591 overlap check:**
  - `origin/integration/sensor-intelligence-v2-20261212` (PR `#591`) already implements `decode_live_v20` (`0x2B`), `Gen5V20Record.clean25HzCoverage` / `fourthBlockFallbackMarkerRaw`, and `packed_cardiac_state_word_raw` / `mirrored_band_state_raw` / `unmapped_cardiac_word_low13_raw` / `cardiac_word_high_bit_raw` in `whoop/records.py`.
  - To avoid duplicating or conflicting with PR `#591`, this PR (`#571`) keeps its code changes scoped strictly to `tools/v18_relationship_audit.py`, `tests/test_v18_relationship_audit.py`, and this census report.

---

## 6. Remaining Blockers / Physical Band Experiments Required

1. **V20 / V26 optical wavelength & SpO2 calibration:** `WhoopPacket` exposes `ledASource`, `ledBSource`, and `pdAMeasrmntPhaseAndPDSource` as raw `UInt8` codes without a client-side wavelength enum; controlled same-device optical/pulse-oximeter reference captures are required before assigning wavelengths or clinical SpO2 calibration.
2. **V18 `inner[26–27]` low 12 bits, bit 12, bit 15, and `inner[97]`:** All are now proven active corpus-wide; controlled physical perturbations (known motion/ECG/optical-saturation/off-wrist transitions) are required to establish physical semantics.
3. **Unsupported revisions & Type 51/52:** Requires observed physical wire frames on WHOOP 5.0/MG before any decoder is added.
