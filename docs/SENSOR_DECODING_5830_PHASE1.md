# STRAP — WHOOP 5.83.0 Sensor Decoding & Bounded Hydration Summary

## 1. Verified Binary & Capture Findings (Read-Only on WHOOP 5.83.0 IPA)

### V21 (`RawDataPacketRev21`, `__swift5_fieldmd @ 0x10ace6998`)
Verified against `whoop5_imu_5043.jsonl` (`WHOOP 5.0` fw `50.43.1.0`):
- `inner[13]` (`UInt8`): `imuPeripheral` (`0x04` observed)
- `inner[14..15]` (`UInt16` LE): `accelODR` (`100` Hz observed)
- `inner[16..17]` (`UInt16` LE): `accelSamples` (`0...100`)
- `inner[18]` (`UInt8`): `accelRange` (`0x03` observed; raw until firmware enum table verified)
- `inner[19]` (`UInt8`): `accelFlags` (`0x00` observed)
- `inner[620..621]` (`UInt16` LE): `gyroODR` (`100` Hz observed)
- `inner[622..623]` (`UInt16` LE): `gyroSamples` (`0...100`)
- `inner[624]` (`UInt8`): `gyroRange` (`0x05` observed; raw)
- `inner[625]` (`UInt8`): `gyroFlags` (`0x02` observed)
- `inner[626..631]` (`3 × Int16` LE): `gyroBiasX`, `gyroBiasY`, `gyroBiasZ`

### R16 / R17 ECG (`RawECGPacket @ 0x10ace6b98`, `FilteredECGPacket @ 0x10ace5a00`)
- All 14 HeartKey status fields align 1:1 with `NativeECGStatus` (`inner[13..23]`), and `RawECGPacket` includes `numberOfLeadsOffSamples`, `leadsOffIRaw`, `leadsOffQRaw` (already decoded by `MGRawECGPacket`).
- In retained local captures (`capture_ecg_20261202_175744.jsonl`: 20 R17 frames; `capture_ecg_20261202_175953.jsonl`: 60 R17 frames), all 80 R17 `0x2B` frames carry zeroed status and `sampleCount = 0` (`nz_samples = 0`).

### V18 Remaining Offsets (`112B` inner frame)
- `inner[13, 30..31, 52, 57..60, 75..95, 102..104, 109..111]`: constant `0x00` across 5,000 retained V18 records; `inner[96]` is constant `0x01`.
- Varying unresolved offsets `[24, 26, 27, 32, 53, 54, 56, 97, 98, 99]` (e.g., `u16(26..27)` spanning `250..3784` in `dec05_history_peek.jsonl`) have no client-side `WhoopPacket` parser in WHOOP 5.83.0 (`ProcessedMetricData` is uploaded raw) and remain preserved verbatim in `V18AuxiliaryDiagnostics`.

### Missing Revisions (`R19`, `R24`, `R28`)
- `StrapSensorDataType` (`0x10a976db0`) maps `R19`, `R24` (`"Processed Steps Data (R24)"`), and `R28` (`"Spectrum Information Packet (R28)"` -> `/pip-metrics-service/v1/sip/upload`), with zero client-side `WhoopPacket` Swift parsers in WHOOP 5.83.0 and zero `0x2F` frames in local captures.

## 2. Production Hydration Fix
- Replaced `BandLink` `limitPerRevision: 300` tail truncation with bounded exact-window queries (`HistoryDatabase.revisionFramesInWindow` + `HistoricalArchiveWriter.revisionEvidenceWithOpticalBursts(windowStartUnix:windowEndUnixExclusive:)`), using the `(source, revision, epoch, subsec, sequence)` `WITHOUT ROWID` primary key B-tree so `PhysiologicalFeatureProvider`, `ActivityMotionIntelligence`, `RespiratoryEvidenceSummary`, `OxygenPipelineAssessment`, and `SleepStager` receive full-window frames.
