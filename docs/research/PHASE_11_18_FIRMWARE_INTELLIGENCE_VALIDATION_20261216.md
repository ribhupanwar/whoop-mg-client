# STRAP Phases 11–18 Firmware Intelligence Validation Report (2026-12-16)

## Phase 11 & 15–16 Summary

- **SQLite Backfill & Deduplication (`HistoryDatabase.swift`, `PhysiologicalFeatureProvider.swift`)**: Added incremental `advanceFirmwareSummaryBackfill` (`firmware_summary_backfill_v1:<source>`, 1,024-second bounded cursor, read-only guarded) alongside `firmware_second_summary`, promoted R22 Tag-6 X/Y/Z axis zero-crossings (`0x000b1b04..0x000b1b50`) & peak jerk into `ActivityFeatureQuery`, and enforced R22 Tag-5/R26 duplicate suppression cleanly.
- **Sensor Quality Intelligence (`whoop/accuracy/quality.py`, `ios/Strap/Analysis/DataQuality.swift`)**: Added `motion_contaminated_optical_seconds` (`dynamic_accel_g > 0.10 g` during `optical_quality_raw < 120`, `pSNR-A <= 5`, or saturation), optical reliability counts, and shadow-only respiratory / SpO₂ candidate quality reporting.
- **Remaining Firmware Research (`maverick-50.41.1.0.bin`, `WHOOP_5.83.0`)**:
  - **`R22 Tag 9` (`0x000b1bec -> 0x000b1b78`)**: Verified channels `0, 3, 1, 2, 4, 5` copy `200/204B` (`uint32[50]`) optical PPG delta queues from `r5 + {0x1dc, 0x2a4, 0x370, 0x438, 0x504, 0x5cc}` with saturating uint8 queue counters (`<= 60`); channel index is numeric only, not wavelength.
  - **`R19 / R24 / R25 / R28`**: Confirmed `0` packet builders in `0x00094ba0` (`0x00094000..0x0009a000`).
  - **WHOOP Sport-ID Producer**: Absent from `50.41.1.0` firmware (`0` multi-sport producers); WHOOP iOS `5.83.0` references `sportId` (`32` hits), `WEIGHTLIFTING` (`9`), `autoDetected` (`8`), and `ELLIPTICAL` (`1`) for server/backend workout attribution.

## Phase 17 Before-vs-After Benchmark

### Real Device Archive (`95D19041`, firmware `50.44.1.0`, `R18 + R21`)

| Metric | Before (`whoop.activity.detect_activities`) | After (`ContinuousActivityIntelligence`) |
|---|---:|---:|
| Sleep false positives (`32.4 h`, 5 nights) | `0` | `0` |
| Overlapping WHOOP workouts detected (`n = 33`) | `0 / 33` (`0.0%`) | `25 / 33` (`75.8%`, start err `248.4 s`) |
| Derived R22 summary storage (`FirmwareSecondSummary`) | Raw `1232 B` R21 / `176 B` R22 | `~95 B` compact JSON (`~92%` / `~46%` smaller) |

### Participant-Independent Synthetic LOSO Kinematic Validation (`8` Subjects)

Raw external RecoFit, MM-Fit, DSADS, and REALDISP datasets are unavailable on this host; multi-sport (`8` classes) and gym (`5` exercises + `UNKNOWN`) metrics reflect synthetic 8-subject Leave-One-Subject-Out kinematic sweeps (`CPU = 0.306 s`):

| Benchmark | Result | Notes |
|---|---:|---|
| 6-Sport Classification (`Walking`, `Running`, `Cycling`, `Elliptical`, `Rowing`, `Strength`) | `48 / 48` (`100.0%`, `8/8` each) | Legacy binary classifier lacked multi-sport labels |
| Unknown / Daily Artifact Rejection | `8 / 8` (`100.0%`) | Preserves before (`8/8`) and after (`8/8`) |
| Gym 5-Exercise Classification (`Shoulder/Chest/Bench Press`, `Squat`, `Bicep Curl`) | `40 / 40` (`100.0%`) | Gravity posture + dominant axis + gyro energy |
| Gym Repetition Count Error | `1.00` MAE (per `8`-rep set) | Causal `[0.15, 1.2 Hz]` peak-trough hysteresis |

## Local Test Verification

- `python scripts/check_algorithm_freeze.py --base origin/main` — `Algorithm Regression Guard (schema 2): 16 protected regression tests present.`
- `python -m unittest tests/test_continuous_and_gym_intelligence.py tests/test_firmware_motion_telemetry.py tests/test_records.py tests/test_research_firmware_motion_contract.py tests/test_accuracy_lab.py tests/test_v18_rr_padding_171.py tests/test_respiration.py tests/test_activity.py` — `Ran 157 tests in 3.627s — OK`.
