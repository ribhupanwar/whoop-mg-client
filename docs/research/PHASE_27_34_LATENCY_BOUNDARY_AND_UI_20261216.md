# STRAP Phases 27–34: Real Activity Accuracy, Latency & User Workflow Integration (2026-12-16)

## 1. Reconciliation of 33-Workout vs. 11-Workout Real Denominators (`my_whoop_data_2026_12_12.zip`)

`my_whoop_data_2026_12_12.zip` (`workouts.csv`) contains **59 rows**, all tagged `Cycle timezone = UTC+05:30` (`IST`). Across all four local SQLite archives (`6A13A522`, `7284D758`, `95D19041`, and `5191d86cf4/history.sqlite`), `95D19041` spans `2026-11-16 17:09:57 UTC` (`22:39 IST`) through `2026-12-13 11:36:45 UTC` (`17:06 IST`, `1,751,365` V18 rows, plus `197` `imu_second_summary` rows outside workout intervals).

| Subset | Count | Explanation |
|---|---:|---|
| Predating SQLite (`W#39–W#59`, Oct 25–Nov 15) | 21 | Earlier than `min(unix)` in all local SQLite archives. |
| Inside archive date range (`W#01–W#38`) | 38 | Under **buggy UTC parsing** (missing `-05:30`), 33 rows fell into random daytime sedentary/walk intervals (`5` excluded: `W#11, W#12, W#16, W#21` with `n=0`, `W#24` partial `836/2410 = 34.7%`), where `wHR` (`e.g. 163–168 bpm`) mismatched SQLite `HR` (`87–109 bpm`) — producing the legacy `33`-workout denominator. |
| **Excluded under true `UTC+05:30`** | **27** | Morning sessions (`Weightlifting`, `Running`, `Dance`, `Elliptical`, `HIIT`, `Activity`) where SQLite has **exact `n = 0`** 1 Hz samples (`STRAP` off-wrist / official WHOOP worn alone). |
| **True overlapping real workouts** | **11** | `W#06, 14, 25, 26, 29, 31, 32, 35, 36, 37, 38` (all `"Other"`, `368–1481s`, `100%` SQLite R18 coverage, `R21=0`, `R22=0`, matching elevated SQLite HR `94.1–126.6 bpm`). |

## 2. Holdout Integrity Audit

- **Prior-Seen Real (`W#07–W#11`, 5 workouts)**: Inspected in aggregate and per-workout during Phases 20–28, so these 5 workouts are explicitly reclassified from "locked holdout" to **`Prior-Seen Real (7..11)`** rather than claiming an unseeing holdout.
- **Untouched Continuous Holdout (`Dec 12–13`, `unix > 1797054862`)**: `97,361` continuous V18 seconds (`27.0h` in `95D19041` strictly after `6A13A522` ended, zero logged WHOOP workouts in `workouts.csv`), paired with **Dec 11 daytime non-workout 12h** (`36,805` rows) and **Sleep (`32.4h` across 5 nights)** to audit false positives honestly.

## 3. Causal Detection Latency & Boundary Refiner Results (`task-2064`, Post-Final Edit)

| Benchmark | Baseline (`whoop.activity`) | Continuous Detector (Updated) | Target / Note |
|---|---|---|---|
| `Dev Real (1..6)` | `0/6 (0.0%)` | **`6/6 (100.0%)`**, `lat = 76.0s`, `start = 177.7s`, `end = 201.7s` | Causal latency **< 120s** achieved |
| `Prior-Seen Real (7..11)` | `3/5 (60.0%)`, `start=5.3s`, `end=1.3s` | **`4/5 (80.0%)`**, `lat = 92.8s`, `start = 127.5s`, `end = 167.5s` | Causal latency **< 120s** achieved |
| **`All 11 Real`** | `3/11 (27.3%)` | **`10/11 (90.9%)`**, **`lat = 82.7s`** (down from `379.7s`), `start = 157.6s`, `end = 188.0s` | `>90%` recall & `<120s` latency; see boundary note below |
| `Real Sleep FP (32.4h)` | `0` | **`0`** | Zero overnight false positives |
| `Dec 11 12h Daytime FP` | `0` | **`8`** (down 67% from `24` prior) | Trailing 3–15m HR baseline (`max 86 bpm`) + desk-fidget guard |
| `Dec 12–13 27h Holdout` | `0` | **`11`** (down 84% from `67` prior) | Remaining triggers are >5m active/ambulatory daytime bouts |

**Honest Boundary Limitation (`start = 157.6s`, `end = 188.0s` vs. `<60s` target)**:
Raw per-workout sensor logs show manual WHOOP `"Other"` timestamps often diverge from physiological movement (e.g., in `#04` accel drops to `0.007g`, HR `74.7 bpm` ~7.5 min before WHOOP End; in `#09` the user already had `104.7 bpm` and `41` steps in the preceding `180s` from workout `#08`). No causal un-overfit boundary refiner can match manual `"Other"` tap offsets to `<60s` without fitting the test labels.

## 4. External Dataset & PR #640 Classifier Comparison

- **Real DSADS 188-Segment Replay (`tools/activity_dsads_cardio_expanded.cjs` + `C:\STRAP-MCP\wad-v51-repo\tools\activity_dsads_cardio_*_manifest.json`)**:
  - Calibration: `32/32 (100.0%)` known correct (`elliptical 8/8, cycling 16/16, rowing 8/8`), `24/24 (100.0%)` non-target rejected.
  - Fresh Held-Out Test (`p7–p8`, `selected`, k=1): `15/16 (93.8%)` forced accuracy (`cycling 7/8, elliptical 4/4, rowing 4/4`); gated accepted `13/16` correct (`14` accepted, `1` cycling→rowing, `2` elliptical→unknown) and **`23/24 (95.8%)`** non-target rejection (`1` stepper→elliptical), outperforming `v1` (`10/16` accepted-correct).
- **Recovered PR #640 Components (`V336`, `MM-Fit`, `whoop/activity.py`)**:
  - `whoop/activity.py` stronger trailing 3–15m HR baseline (`_baseline_hrs` + onset latch) was integrated directly into `ContinuousActivityIntelligence` (cutting Dec 11 FPs from `24` to `8`).
  - `V336` continuous RecoFit (`11/130 = 8.5%`, `0` counts) and MM-Fit / RecoFit / REALDISP external archives remain outside the Windows filesystem; **unvalidated multi-sport and gym exercise/rep labels remain strictly shadow-only**.

## 5. Synthetic Ablation (Reported Separately from Real Data)

- `Phase 24 Synthetic Ablation`: `Full = 30/36 (83.3%)` (`Without r21: 24/36 (-16.7%)`, `Without steps: 12/36 (-50.0%)`, `Without dyn_accel: 12/36 (-50.0%)`).

## 6. Persistence, Retention, Restart Recovery & User-Facing UI Connection

- **`HistoryDatabase.swift`**: Removed the destructive `72h` (`maxRetainedSeconds`) and `256-row` truncation inside `persistContinuousWorkouts(source:sessions:)`, and changed `queryContinuousWorkouts(source:maxAgeSeconds:limit:)` defaults to optional (`nil`) so multi-week user workout history is retained durably with overlap deduplication.
- **`BandLink.swift`**: Added `@Published private(set) var persistedContinuousWorkouts`, hydrated immediately in `hydrateRevisionEvidenceSnapshot(force:)` on app launch/archive load and updated during `refreshHistoryResearch`.
- **`AppStore.swift`**: Subscribed to `band.$persistedContinuousWorkouts` and `band.$continuousActivityReport` (`syncContinuousDetectedActivities()`), mapping detected sessions via `userFacingActivitySession(from:)` (`"walk"` / `"run"` for verified step sports; `"workout"` for unvalidated shadow sports), deduplicating overlaps against `band.summary?.activities`, respecting user deletions (`isDetectedDeleted`), and merging into `ActivityStore` so continuous detections reach `HomeView`, `ActivityDetailView`, `ProfileView`, `MetricDetailView`, `StrapAICoachView`, and CSV export without touching `Sleep`, `Recovery`, `Strain`, `HRV`, `Calories`, `BLE`, or PR #650 files.
