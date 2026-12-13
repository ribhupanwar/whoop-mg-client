# STRAP × OpenStrap Protocol Import & V18 Byte-Coverage Matrix (2026-12-13)

Sources compared:
- `OpenStrap/protocol` (`0a7160d`, PR #95, #96, #103, #109, #110, #114) — AGPL-3.0 attribution preserved.
- `STRAP` (`ios/Strap/Protocol/`, `whoop/`) + WHOOP 5.83.0 IPA / Ghidra 12.2 / retained MG captures (`V18Record.swift`).

## 1. Protocol & Framing Comparison Matrix

| Component | OpenStrap Reference | STRAP Status | Production / Research Consumer |
|---|---|---|---|
| **CRC-32 Slicing-by-4** | `crc.dart` (`51b587f`, PR #114) | **Ported to native Swift** (`BandChecksums.swift`) | `Gen5Frame.parseChecked` |
| **CRC-16/MODBUS Header** | `crc.dart` (`crc16Modbus`) | **Already implemented** (`BandChecksums.swift`) | `Gen5Frame.build`, `FrameReassembler` |
| **Offset-Cursor Frame Reassembler** | `framing.dart` (`1f37911`, `3f2545d`) | **Improved beyond reference** (`Gen5Frame.FrameReassembler` + timeout/budget guards) | `HistoryNotificationDecoder` |
| **Phantom-Header Give-Up Scan** | `framing.dart` (`c0b85e6`, PR #110) | **Ported to native Swift** (bounded scan `completeFrameOffsetWithinPending` enabled on `HistoryNotificationDecoder` with `truncatedFramesLost` -> strict no-trim protection) | `HistoryNotificationDecoder`, `BandLink.recordReassembly` |
| **Gen5 Non-0x2F Historical Gate** | `PR #109` (`f436acb`) | **Ported to native Swift** (`Gen5ProtocolGates.isHistoricalPacket`) | `HistoryNotificationDecoder` |
| **Short 0x2B Non-HR Rejection** | `PR #103` (`368ae40`) | **Ported to native Swift** (`Gen5ProtocolGates.isValidRealtime43Packet`) | Live `0x2B` consumers |
| **Format-2 Header Detection vs Complete Decoding** | `framing.dart` (`frameRevOk`) | **Detection only** (`header[1] != 0x01` increments `unsupportedFormatHeaders` / `observedUnsupportedFormats` without crashing; complete Format-2 payload decoding is **unsupported / unverified**) | `Gen5Frame`, `BandLink` |
| **WHOOP 4 Realtime96 Raw Parser** | `realtime96.dart` | **Ported (Python reference)** (`whoop/realtime96.py`) | Diagnostic corpus inspection |
| **R24/R25 WHOOP 4 Tail & PPG** | `v24_status.dart`, `v25_samples.dart` | **Research-verified / Gen4 scoped** (`V25` matches `V26` delta encoder) | Reference only (STRAP targets Gen5/MG) |
| **R9/R10/R11/R12/R19/R28** | `records.dart` + PR #96 (`R11` lanes 38/238) | **Already audited / Gen4 vs R10/R16–R26** (`V22` / `V20` / `V21` / `MGEcgPacket`) | `Gen5V20Record`, `Gen5IMUBuffer`, `MGEcgPacket` |

## 2. V18 112-Byte Inner Record Field & Unknown-Offset Coverage Matrix

Aligned directly against `ios/Strap/Protocol/V18Record.swift`:

| Inner Offsets | Width | Endian | Raw Type | Candidate / Decoded Meaning (`V18Record.swift`) | Evidence Status | Production / Research Consumer | Confidence |
|---|---|---|---|---|---|---|---|
| `0` | 1 | — | `u8` | Packet type (`0x2F` Historical Data) | Verified | `V18Decoder`, `Gen5ProtocolGates` | High |
| `1` | 1 | — | `u8` | Record revision (`18` / `0x12`) | Verified | `V18Decoder`, `HistoryNotificationDecoder` | High |
| `2` | 1 | — | `u8` | Flags (`bit 7`: optical rate `25/50 Hz`) | Verified | `BandRecordHeader` | High |
| `3..6` | 4 | LE | `u32` | Sequence index (monotonic record index, not Unix) | Verified | `BandRecordHeader`, `HistoryTransferEngine` | High |
| `7..10` | 4 | LE | `u32` | Unix timestamp (seconds) | Verified | All time-series & SQLite indexing | High |
| `11..12` | 2 | LE | `u16` | Subsecond Q15 fraction (`val / 32768`) | Verified | `BandRecordHeader` | High |
| `13` | 1 | — | `u8` | Unverified low-entropy byte | Unverified | Preserved in raw capture archive | Unverified |
| `14` | 1 | — | `u8` | Heart rate BPM (`25...230` valid; `0` off-skin) | Verified | `V18Sample.heartRate` | High |
| `15` | 1 | — | `u8` | RR count (`0...4`) + padding check | Verified | `V18Sample.rrPaddingValid` | High |
| `16..23` | 8 | LE | `4 × u16` | R-R intervals in ms (`200...3000`) | Verified | `Hrv`, `Respiration`, `SleepStager` | High |
| `24` | 1 | — | `u8` | Auxiliary cardiac/motion candidate byte | Candidate | `V18Sample.auxiliaryDiagnostics` (raw) | Candidate |
| `25` | 1 | — | `u8` | `cardiacFlags` | Verified (bits partially unresolved) | `V18Sample.cardiacFlags` | High/Cand. |
| `26..27` | 2 | — | `2 × u8` | Active packed cardiac bitfields | Candidate | `V18Sample.auxiliaryDiagnostics` | Candidate |
| `28` | 1 | — | `u8` | `hrQualityFlags` (bit 7 unset in clean captures) | Verified | `V18Sample.hrQualityFlags` | High |
| `29` | 1 | — | `u8` | `heartRateAlt` / skin contact wearing byte | Verified | `V18Sample.heartRateAlt`, `wearing` | High |
| `30..31` | 2 | LE | `u16` | `packedRRRaw` candidate | Candidate | `V18Sample.auxiliaryDiagnostics` | Candidate |
| `32` | 1 | — | `u8` | `cardiacStatusRaw` bitfield | Candidate | `V18Sample.auxiliaryDiagnostics` | Candidate |
| `33..36` | 4 | LE | `f32` | `dynamicAccelG` (`0...fullScaleG`; byte 35 is float byte, never RR) | Verified | `V18Sample.dynamicAccelG` | High |
| `37..48` | 12 | LE | `3 × f32` | `gravityXG`, `gravityYG`, `gravityZG` (`g`) | Verified | `V18Sample.gravityXG/YG/ZG` | High |
| `49..50` | 2 | LE | `u16` | `stepCounter` (monotonic `UInt16` step counter) | Verified | `V18Sample.stepCounter`, `DailyStepLedger` | High |
| `51` | 1 | — | `u8` | `stepCadence` (`UInt8` cadence) | Verified | `V18Sample.stepCadence` | High |
| `52` | 1 | — | `u8` | Unverified byte between `stepCadence` and `alternateStepCounterRaw` | Unverified | Preserved in raw capture archive | Unverified |
| `53..54` | 2 | LE | `u16` | `alternateStepCounterRaw` (alternate counter candidate) | Candidate | `V18AuxiliaryDiagnostics.alternateStepCounterRaw` | Candidate |
| `55` | 1 | — | `u8` | `activityClass` | Verified | `V18Sample.activityClass` | High |
| `56` | 1 | — | `u8/i8` | `stepOverrideRaw` (step override candidate, e.g. `0x00`/`0x10`) | Candidate | `V18AuxiliaryDiagnostics.stepOverrideRaw` | Candidate |
| `57..60` | 4 | — | `4 × u8` | Unverified telemetry bytes | Unverified | Raw capture archive only | Unverified |
| `61..62` | 2 | LE | `i16` | `tempAux1C` (`val / 10.0` C) | Verified | `V18Sample.tempAux1C` | High |
| `63..64` | 2 | LE | `i16` | `tempAux2C` (`val / 10.0` C) | Verified | `V18Sample.tempAux2C` | High |
| `65..66` | 2 | LE | `i16` | `skinTempC` (`val / 100.0` C) | Verified | `V18Sample.skinTempC`, `NightTemperature` | High |
| `67..68` | 2 | LE | `u16` | `statusWord` (optical status word) | Verified | `V18Sample.statusWord` | High |
| `69..70` | 2 | LE | `u16` | `statusWord1` (optical status word 1) | Verified | `V18Sample.statusWord1` | High |
| `71..72` | 2 | LE | `u16` | `statusWord2` (optical status word 2) | Verified | `V18Sample.statusWord2` | High |
| `73` | 1 | — | `u8` | `sleepStateByte` (`(raw >> 4) & 0x03` coarse state) | Verified | `V18Sample.sleepStateByte`, `V18Sample.sleepState` | High |
| `74` | 1 | — | `u8` | `spo2CandidateRaw` (`70..100` pct / `0x80` saturated / diag) | Verified (candidate only) | `V18Sample.spo2CandidatePct` (never clinical SpO2) | High (gate) |
| `75..96` | 22 | — | `22 × u8` | Unverified optical/reserved block | Unverified | Raw capture archive only | Unverified |
| `97..99` | 3 | — | `3 × u8` | Optical baseline / LED auxiliary candidates | Candidate | `V18Sample.auxiliaryDiagnostics` (`97..99`) | Candidate |
| `100` | 1 | — | `i8` | `psnrB` (signed byte) | Verified | `V18Sample.psnrB` | High |
| `101` | 1 | — | `i8` | `psnrA` (signed byte) | Verified | `V18Sample.psnrA` | High |
| `102..104` | 3 | — | `3 × u8` | Unverified tail bytes | Unverified | Raw capture archive only | Unverified |
| `105..108` | 4 | LE | `f32` | `signalQualityLogVariance` | Verified | `V18Sample.signalQualityLogVariance` | High |
| `109..111` | 3 | — | `3 × u8` | Unverified tail bytes | Unverified | Raw capture archive only | Unverified |
