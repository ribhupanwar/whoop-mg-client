# STRAP × OpenStrap Protocol Import & V18 Byte-Coverage Matrix (2026-12-13)

Sources compared:
- `OpenStrap/protocol` (`0a7160d`, PR #95, #96, #103, #109, #110, #114) — AGPL-3.0 attribution preserved.
- `STRAP` (`ios/Strap/Protocol/`, `whoop/`) + WHOOP 5.83.0 IPA / Ghidra 12.2 / retained MG captures.

## 1. Protocol & Framing Comparison Matrix

| Component | OpenStrap Reference | STRAP Status | Production / Research Consumer |
|---|---|---|---|
| **CRC-32 Slicing-by-4** | `crc.dart` (`51b587f`, PR #114) | **Ported to native Swift** (`BandChecksums.swift`) | `Gen5Frame.parseChecked` |
| **CRC-16/MODBUS Header** | `crc.dart` (`crc16Modbus`) | **Already implemented** (`BandChecksums.swift`) | `Gen5Frame.build`, `FrameReassembler` |
| **Offset-Cursor Frame Reassembler** | `framing.dart` (`1f37911`, `3f2545d`) | **Improved beyond reference** (`Gen5Frame.FrameReassembler` + timeout/budget guards) | `HistoryNotificationDecoder` |
| **Phantom-Header Give-Up Scan** | `framing.dart` (`c0b85e6`, PR #110) | **Ported to native Swift** (`FrameReassembler.completeFrameOffsetWithinPending` opt-in + `truncatedFramesLost`) | `FrameReassembler` |
| **Gen5 Non-0x2F Historical Gate** | `PR #109` (`f436acb`) | **Ported to native Swift** (`Gen5ProtocolGates.isHistoricalPacket`) | `HistoryNotificationDecoder` |
| **Short 0x2B Non-HR Rejection** | `PR #103` (`368ae40`) | **Ported to native Swift** (`Gen5ProtocolGates.isValidRealtime43Packet`) | Live 0x2B consumers |
| **Format-2 Framing (`header[1] != 0x01`)** | `framing.dart` (`frameRevOk`) | **Already implemented** (`unsupportedFormatHeaders` + `observedUnsupportedFormats`) | `Gen5Frame`, `BandLink` |
| **WHOOP 4 Realtime96 Raw Parser** | `realtime96.dart` | **Ported (Python reference)** (`whoop/realtime96.py`) | Diagnostic corpus inspection |
| **R24/R25 WHOOP 4 Tail & PPG** | `v24_status.dart`, `v25_samples.dart` | **Research-verified / Gen4 scoped** (`V25` matches `V26` delta encoder) | Reference only (STRAP targets Gen5/MG) |
| **R9/R10/R11/R12/R19/R28** | `records.dart` + PR #96 (`R11` lanes 38/238) | **Already audited / Gen4 vs R10/R16–R26** (`V22` / `V20` / `V21` / `MGEcgPacket`) | `Gen5V20Record`, `Gen5IMUBuffer`, `MGEcgPacket` |

## 2. V18 112-Byte Inner Record Field & Unknown-Offset Coverage Matrix

Priority offsets audited across retained V18 captures, OpenStrap `gen5_records.dart`, and STRAP `V18Record.swift`:

| Inner Offsets | Width | Endian | Raw Type | Candidate Meaning | Verified Meaning | Firmware / Applicability | Production Consumer | Confidence |
|---|---|---|---|---|---|---|---|---|
| `0` | 1 | — | `u8` | Packet type | `0x2F` Historical Data | All Gen5 / MG | `V18Decoder`, `Gen5ProtocolGates` | High |
| `1` | 1 | — | `u8` | Record revision | `18` (`0x12`) | Gen5 / MG | `V18Decoder`, `HistoryNotificationDecoder` | High |
| `2` | 1 | — | `u8` | Flags | Bit 7: optical rate flag (`25/50 Hz`) | Gen5 / MG | `BandRecordHeader` | High |
| `3..6` | 4 | LE | `u32` | Sequence index | Monotonic record index (not Unix) | Gen5 / MG | `BandRecordHeader`, `HistoryTransferEngine` | High |
| `7..10` | 4 | LE | `u32` | Timestamp | Unix seconds | Gen5 / MG | All time-series & SQLite indexing | High |
| `11..12` | 2 | LE | `u16` | Subsecond | Q15 fraction (`val / 32768`) | Gen5 / MG | `BandRecordHeader` | High |
| `13` | 1 | — | `u8` | Reserved/mode | Unverified low-entropy byte (preserved raw) | Gen5 / MG | Preserved in raw SQLite frame | Unverified |
| `14` | 1 | — | `u8` | Heart rate | BPM (`25...230` valid; `0` off-skin) | Gen5 / MG | `V18Sample.heartRate` | High |
| `15` | 1 | — | `u8` | RR count | Valid RR intervals (`0...4`) + padding check | Gen5 / MG | `V18Sample.rrPaddingValid` | High |
| `16..23` | 8 | LE | `4 × u16` | RR intervals | R-R intervals in ms (`200...3000`) | Gen5 / MG | `Hrv`, `Respiration`, `SleepStager` | High |
| `24` | 1 | — | `u8` | Cardiac auxiliary byte | Candidate cardiac/motion flag | Gen5 / MG | `V18Sample.auxiliaryDiagnostics` (raw) | Candidate |
| `25..27` | 3 | LE | `u8` | Cardiac / packed status | `25` unknown; `26–27` active bitfields | Gen5 / MG | Preserved in `auxiliaryDiagnostics` | Candidate |
| `28` | 1 | — | `u8` | HR quality flags | Diagnostic flags (bit 7 unset in clean captures) | Gen5 / MG | `V18Sample.hrQualityFlags` | High |
| `29` | 1 | — | `u8` | Skin contact / off-wrist | `wearing` indicator | Gen5 / MG | `V18Sample.wearing` | High |
| `30..31` | 2 | LE | `u16` | Packed RR / auxiliary | `packedRRRaw` candidate | Gen5 / MG | `V18Sample.auxiliaryDiagnostics` | Candidate |
| `32` | 1 | — | `u8` | Cardiac status raw | `cardiacStatusRaw` bitfield | Gen5 / MG | `V18Sample.auxiliaryDiagnostics` | Candidate |
| `33..36` | 4 | LE | `f32` | Dynamic acceleration | Magnitude `g` (never misread byte 35 as RR!) | Gen5 / MG | `V18Sample.dynamicAccelG` | High |
| `37..48` | 12 | LE | `3 × f32` | Gravity X/Y/Z | Gravity vector components (`g`) | Gen5 / MG | `V18Sample.gravityXG/YG/ZG` | High |
| `49..52` | 4 | LE | `u32` | Step motion counter | Monotonic step counter (PR #606 / DailyStepLedger) | Gen5 / MG | `V18Sample.stepCounter`, `DailyStepLedger` | High |
| `53..55` | 3 | LE | `u16/u8` | Aux step/override | `53..54` alt step counter candidate; `55` cadence | Gen5 / MG | `V18Sample.stepCadence`, `auxiliaryDiagnostics` | High/Cand. |
| `56` | 1 | — | `u8` | Step override flag | `{0: false, 0x10: true}` candidate | Gen5 / MG | `V18Sample.auxiliaryDiagnostics` | Candidate |
| `57..60` | 4 | LE | `u8/f32` | Unknown telemetry | Preserved raw; unverified | Gen5 / MG | Raw capture archive only | Unverified |
| `61..66` | 6 | LE | `3 × i16` | Thermal channels | `skinTempC` (`61..62`) & `tempAux1C/2C` (`63..66`) | Gen5 / MG | `V18Sample.skinTempC`, `NightTemperature` | High |
| `67..71` | 5 | LE | — | Optical status words | `statusWord`, `statusWord1`, `statusWord2`, photodiode mean B | Gen5 / MG | `V18Sample` optical diagnostics (PR #591/#573) | High |
| `72..73` | 2 | — | `u8/u8` | Optical PSNR | `psnrA` (`73`), `psnrB` (`72`) | Gen5 / MG | `OxygenHighSignalEvidence` quality gate | High |
| `74` | 1 | — | `u8` | SpO₂ candidate | Tri-mode (`absent`/`pct 70..100`/`saturated 0x80`/`diag`) | Gen5 / MG | `V18Sample.spo2CandidatePct` (candidate only) | High (gate) |
| `75..96` | 22 | — | — | Log variance / reserved | Includes `signalQualityLogVariance`; remaining reserved raw | Gen5 / MG | `V18Sample.signalQualityLogVariance` + raw | Partial |
| `97..101` | 5 | — | `u8` | Optical baseline / LED | Photodiode / LED baseline candidates & flags | Gen5 / MG | `V18Sample.auxiliaryDiagnostics` (`97..99`) | Candidate |
| `102..111` | 10 | — | `u8` | Tail & sleep state | `sleepStateByte` (`sleepState` bits 4–5 = coarse wake/still/sleep/up) | Gen5 / MG | `V18Sample.sleepState`, raw archive | High (`sleepState`) / Unv. tail |
