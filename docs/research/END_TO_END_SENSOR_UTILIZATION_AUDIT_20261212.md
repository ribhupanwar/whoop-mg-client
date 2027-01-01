# End-to-End Sensor Utilization Audit & Overnight Multi-Modal Replay

**Date:** 2026-12-12  
**Branch / PR:** `research/v18-direct-zip-relationships-20261211` (PR `#571`, coordinated without overlap with PR `#591`)  
**Scope:** End-to-end audit of all 46 decoded sensor fields/types from BLE acquisition (`BandLink.swift`) through persistence (`HistoryDatabase.swift`, `HistoricalArchiveWriter.swift`, `HistoryAnalysisCache.swift`), feature processing (`PhysiologicalFeatureProvider.swift`, `Respiration.swift`, `VitalAccuracyV3.swift`, `NativeSensorSnapshot.swift`, `StepCounter.swift`, `SleepDetect.swift`, `SleepStager.swift`, `Metrics.swift`), and UI publication (`HealthView.swift`, `HomeView.swift`, `MetricDetailView.swift`, `DataQualityView.swift`, `SleepAnalysisView.swift`).

---

## 1. End-to-End Utilization Classification

| Utilization Tier | Decoded Fields / Types | Current Role & Boundary |
|---|---|---|
| **Active End-to-End (ACQ/DB -> FEAT -> UI)** | `heartRate`, `rrIntervalsMS`, `activityClass`, `signalQualityLogVariance`, `MGEcgPacket` | Production physiological & UI consumers (protected by Algorithm Regression Guard). |
| **Feature-Consumed (DB -> FEAT, derived UI)** | `rrPaddingValid`, `dynamicAccelG`, `gravityX/Y/Z`, `stepCounter`, `stepCadence`, `skinTempC`, `sleepState`, `hrQualityFlags`, `spo2CandidateRaw/Pct/Kind`, `psnrA/B`, `Gen5V20Record`, `Gen5V26Record`, `V26RespiratoryEvidence`, `Gen5IMUBuffer` | Persisted and consumed by sleep, step, respiration, or feature-provider pipelines; derived scores surface in UI without exposing uncalibrated raw candidates. |
| **Persisted in DB Only (Unused in FEAT/UI on `#571` base)** | `tempAux1C`, `tempAux2C`, `sleepStateByte` (raw), `cardiacFlags` (`inner[25]`), `heartRateAlt` (`inner[29]`), `statusWord/1/2` | `statusWord/1/2` are wired into optical quality consumers in PR `#591`; `tempAux1C/2C`, `cardiacFlags`, and `heartRateAlt` remain retained for future validated calibration. |
| **Shadow-Only (`NativeSensorSnapshot`)** | `V20MultiChannelPulseEvidence`, `V26PulseEvidence` | Research/shadow estimators; intentionally isolated from frozen physiological scores. |
| **Protocol-Decoded / Diagnostic-Only** | `auxiliaryDiagnostics` (`24, 26–27, 30–31, 32, 53–54, 56, 97, 98, 99`), `availablePSNRA/B`, `opticalSaturated`, `irSourceSelected`, `hrQualityCounter`, `strapFitStateRaw`, `R17EcgDiagnostics` (wired in `#591`), `PuffinPackEvent` | Preserved for diagnostics and future evidence-gated adoption without altering frozen metrics. |

---

## 2. Retained Historical SpO2 & Multi-Modal Respiration Replay

### 2.1 SpO2 Candidate (`inner[74]`) Availability
- **Full 24/7 Archive Census (3,370,418 V18 occurrences):**
  - Archive 0 (`1,723,789`): `absent = 1,710,169` (99.21%), **`pct (70..100) = 7,369` (0.427%)**, `saturated (bit 7) = 3,527` (0.205%), `diagnostic = 2,724` (0.158%).
  - Archive 1 (`1,646,629`): `absent = 1,633,429` (99.20%), **`pct (70..100) = 7,112` (0.432%)**, `saturated (bit 7) = 3,436` (0.209%), `diagnostic = 2,652` (0.161%).
- **Overnight Sleep Span (`2026-12-11`, 2.50 h stitched, `9,009` unique V18 seconds):**
  - `112` valid `spo2_candidate_pct` values (**1.24%** of sleep seconds; up to **5.0%** in individual 10-minute stillness bursts), `median = 94%`.
  - Correctly kept out of clinical SpO2 UI until simultaneous fingertip pulse-oximeter validation resolves cross-device calibration.

### 2.2 V18 RSA vs V26 vs V20 Respiratory Comparison (`2026-12-11` Identical Windows)
- **V18 RSA (`whoop.health.resp_rate_from_rr`):**
  - On single 40-second V26 burst windows: returns `None` (`longest unbroken stretch 40 s, short of 150 s`).
  - On stitched 2.50-hour overnight span (`11,372` RR beats): returns `None` (`Insufficient RSA consensus: 8/27 eligible windows agree`).
  - On `±3 min` windows around the 7 overnight V26 bursts: 5/7 return `None`; 2/7 return `21.6` and `22.5` bpm (1 window each).
- **V26 40-Second Optical Bursts:**
  - Band emits one 40-second V26 burst every ~20 minutes during overnight sleep (`00:17`, `00:37`, `00:57`, `01:17`, `01:38`, `01:58`, `02:18`).
  - 1-Hz RIIV DFT across those 7 bursts yields median `10.5` bpm (`9.0–12.5` bpm on higher relative-power `0.19–0.34` bursts), demonstrating why V26 optical respiration (`V26RespiratoryEvidence`) fills overnight gaps where V18 RSA lacks multi-window consensus.
- **V20 Optical (`0x2F` rev 20):** `0` frames present in the overnight historical captures (emitted only on explicit live `START_RAW_DATA` optical capture).

---

## 3. Wire-Recovered Firmware Metadata (`0x31/0x01` `HISTORY_START`)

Using `decode_history_start_wire()` on retained captures recovers firmware, sigproc, and hardware identity directly from CRC-verified wire frames without relying on JSONL markers:
- Retained Dec 11 ZIP captures: `firmware = 50.43.1.0`, `sigproc = 12.0.4`, `hardwareFamily = 13`, `pcbaRevision = 69`, `opticalRevision = 0`.
- Retained `post-firmware-research.log`: `firmware = 50.44.1.0`, `sigproc = 12.0.6`, `hardwareFamily = 13`, `pcbaRevision = 69`, `opticalRevision = 0`.

---

## 4. Safe Physical Testing Protocol & Remaining Blockers

All future physical validation must use **normal resting breathing, ordinary walking, safe off-wrist/on-wrist transitions, and simultaneous FDA-cleared fingertip pulse-oximeter observations**. **Never deliberately induce oxygen desaturation.**

Remaining blockers requiring safe physical captures:
1. `ledASource` (`1..4`) optical wavelength mapping (dark cover + visual/optical LED observation during `START_RAW_DATA` R20).
2. Resting/overnight paired SpO2 candidate (`inner[74]`) + R20 + fingertip pulse-oximeter agreement.
3. Timestamped resting/walking/off-wrist capture for active V18 cardiac bitfields (`inner[26–27]` low 12b / bit 12 / bit 15, `inner[24]` bit 6–7, `inner[97]`).
