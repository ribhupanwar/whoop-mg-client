# V20/V26 Optical Acquisition Identity, IPA Metadata & Physical Experiment Plan

**Date:** 2026-12-12  
**Branch / PR:** `research/v18-direct-zip-relationships-20261211` (PR `#571`)  
**Primary Sources:** Decrypted WHOOP `5.83.0` IPA (`WhoopPacket` `__swift5_types` / `__swift5_fieldmd`), physical 90s R20 capture (`live-optical-r20_20261211_232605.log`), physical `50.44.1.0` capture (`post-firmware-research.log`), and STRAP utilization audit (non-overlapping with PR `#591`).

---

## 1. IPA `WhoopPacket` Sensor & Firmware Configuration Metadata

Exhaustive `__swift5_types` scan of `WhoopPacket` (274 non-error types) establishes:

1. **Client-Parsed vs Cloud-Opaque Sensor Revisions (`StrapSensorDataType @0x10a976db0`):**
   - Enumerates all 15 revisions: `R9, R10, R11, R12, R16, R17, R18, R19, R20, R21, R22, R24, R25, R26, R28`.
   - `StrapSensorDataEnvelopePacket @0x10a976d78` only unwraps the 13-byte header (`packetType, revisionRaw, flags, sequenceNumber, epoch, payload, expectedInterval`). R18, R22, R26, and unsupported revisions `R9, R12, R19, R24, R25, R28` are **opaque on the iOS client** (parsed server-side).
   - Client-side payload parsers exist ONLY for: `RawDataPacketRev10` (Gen4), `RawDataPacketRev11` (Gen4 optical), `RawDataPacketRev20` (Gen5 optical), `RawDataPacketRev21` (Gen5 IMU), `RawLabradorPacket` / `FilteredLabradorPacket` (R16/R17 ECG), and `IMUPacket` (`@0x10a978bb8`).
2. **Wire-Proven Firmware & Hardware Identity (`HistoryStartEventPacket @0x10a9794c4`):**
   - `HistoricalMetadataEventType @0x10a976d5c` has 4 cases: `historyStart (1)`, `historyEnd (2)`, `historyComplete (3)`, `historyStartSemVerCapable (4)`.
   - Physical `0x31/0x01` frame from `post-firmware-research.log` (40 bytes) verifies byte-for-byte:
     - `[3:7]` epoch `u32`, `[7:9]` subsec `u16`, `[9:13]` `hardwareFamily=13`, `[13:17]` `pcbaRevision=69`, `[17:21]` `opticalRevision=0`, `[21:37]` `firmware=50.44.1.0` (`4 × u32`), `[37:40]` `sigproc=12.0.6` (`3 × u8`).
   - Added `decode_history_start_wire()` to `tools/v18_relationship_audit.py` so future archive audits can attribute firmware/sigproc/hardware identity directly from CRC-verified wire frames (distinct from JSONL `"marker:"` rows).
3. **Device Config & Feature Flag Packets (`0x10a97706c..0x10a978458`):**
   - `RemoteDeviceConfigSync` and `FirmwareFeatureFlags` exchange string-keyed config values (`keyStringId`, `valueString`) fetched from WHOOP's cloud; no hardcoded wavelength or ADC calibration table exists in `WhoopPacket`.
4. **Status & Condition Packets:**
   - `StrapConditionReportPacket @0x10a9793d0`: `flashBacklogInPages`, `flashBacklogInTenthsOfPercent`, `socInTenthsOfPercent`, `flashStatus`, `chargingStatus` (`off/on/unknown`), `wristState` (`off/on/unknown`), `padding`.
   - `BatteryLevelEventPacketRev2/3 @0x10a979244..0x10a97927c`: includes `timeToEmpty` and `timeToFull` (days/hours/mins).

---

## 2. V20/V26 Optical Acquisition Identity, Emitter/Detector Relationships & Scaling Candidates

From `live-optical-r20_20261211_232605.log` (90 physical `0x2B` Rev 20 frames = 90 s at 25 Hz; `afePeripheral=4`, `collectionConfiguration=0`, `sampleRate=25 Hz`):

| Block | `ledA` (src @ drive) | `ledB` (src @ drive) | `pdA` (sel, rng, off) | `pdB` (sel, rng, off) | Observed ADC Range (`pdA` / `pdB`) | Sat | Interpretation (Bounded) |
|---|---|---|---|---|---|---:|---|
| **0** | `1 @ 2200` | `4 @ 4400` | `(3, 32, 800)` | `(4, 32, 800)` | `-61,255..524,287` / `-44,202..524,287` | 5 / 4 | Driven dual-emitter channel with active DAC offset (`800`); negative values confirm hardware DC cancellation. |
| **1** | `3 @ 5300` | `4 @ 0` | `(1, 16, 0)` | `(2, 16, 0)` | `count=0` | — | Inactive in `collectionConfiguration=0`. |
| **2** | `2 @ 5300` | `4 @ 0` | `(1, 32, 0)` | `(2, 32, 0)` | `count=0` | — | Inactive in `collectionConfiguration=0`. |
| **3** | `2 @ 0` | `4 @ 0` | `(3, 32, 0)` | `(4, 32, 0)` | `175..301` (`mean 220`) / `148..279` (`mean 201`) | 0 / 0 | **Dark / ambient baseline** (`driveA=0, driveB=0`; zero pulsatile autocorrelation `r < 0.10`). |
| **4** | `2 @ 200` | `4 @ 0` | `(3, 32, 0)` | `(1, 32, 0)` | `32,841..157,744` (`mean 121,648`) / `5,274..21,345` (`mean 11,408`) | 0 / 0 | Driven single-emitter unsaturated channel; `10.66×` DC ratio between `pdA (sel=3)` and `pdB (sel=1)` under identical `ledA=2 @ 200`, consistent with near vs far photodiode spacing. |

- **Physical Scaling Candidate (Unverified Hypothesis):** `pdARange` (`16` or `32`) and `pdAOffset` (`0` or `800`) behave like AFE full-scale current range (µA) and DAC ambient/DC cancellation offset, with signed 20-bit ADC output (`-524,288..+524,287`). **Not promoted to physical µA or calibrated SpO2 without bench/reference validation.**
- **Existing STRAP Waveform Utilization Audit:**
  - `V26RespiratoryEvidence` is already wired into `PhysiologicalFeatureProvider`, `Respiration`, `VitalAccuracyV3`, `BandLink`, `HistoricalArchiveWriter`, `HistoryDatabase`, and `NativeSensorSnapshot`.
  - `V20MultiChannelPulseEvidence` and `V26PulseEvidence` are wired into `NativeSensorSnapshot` as shadow/research evidence (preserving frozen physiological scores).
  - PR `#591` already adds `decode_live_v20`, `Gen5V20Record.clean25HzCoverage`, and `fourthBlockFallbackMarkerRaw`; not duplicated here.

---

## 3. Exact Controlled Physical Experiments Required

1. **Optical Wavelength Assignment (`ledASource` 1/2/3/4):** Record 30s R20 (`0x2B`) under dark cover, then expose the optical window sequentially to narrowband green (~525 nm), red (~660 nm), and IR (~940 nm) sources (or inspect illuminated LED color visually per active `ledASource` during `START_RAW_DATA` optical capture) to map `ledASource` codes `1, 2, 3, 4` to physical wavelengths without guessing.
2. **SpO2 Ratio-of-Ratios Calibration:** Paired simultaneous R20 (`0x2B`, with both red & IR blocks active) + V18 (`inner[74]`) + FDA-cleared fingertip pulse oximeter across controlled breath-hold desaturation (e.g. 99% -> 90% SpO2).
3. **V18 Active Cardiac Bitfields (`inner[26–27]` low 12b / bit 12 / bit 15, `inner[24]` bit 6–7, `inner[97]`):** Controlled 10-minute capture with timestamped transitions: (a) seated rest with reference ECG, (b) deliberate strap lift / ambient light saturation (to trigger `statusWord` slot 0/2 upper nibble and `inner[97]`), (c) brisk walking transition (to trigger `inner[56]` `0x00 <-> 0x10` step override), and (d) off-wrist -> on-wrist settle.
