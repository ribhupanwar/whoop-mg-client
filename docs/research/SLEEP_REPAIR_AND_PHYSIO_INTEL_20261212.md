# STRAP — Sleep Repair Root Cause & Shadow Cardiac/Training Intelligence (2026-12-12)

## 1. Priority 1 — Forensic Root Cause of the 3 Broken Sleep Records

All three dates had **99.8%–100.0% complete raw V18 history** in `history.sqlite` (`97.3%–98.0%` quiet, `max_gap <= 61 s`), and `detect_sleep` already detects the full overnight sleep on every one of them:

| Date | Persisted `strap.days.v1` | WHOOP Reference | `detect_sleep` on SQLite | Exact Root Cause in `DailyAnalysis.replacesSleep` |
|---|---|---|---|---|
| **2026-11-28** | `0.995 h` (`22:31 → 23:40` evening fragment!) | `7.53 h` asleep (`22:28 → 06:37`, 8.15h in-bed) | **`7.34 h`** (`22:57 → 06:17`, quiet 0.98) | `upgradeReconcile` allowed a rolling-window evening fragment (`< 2.5 h`) to replace a reliable morning overnight sleep without proving the archive covered the previous morning window |
| **2026-12-03** | `1.27 h` (`05:13 → 06:40` final tail!) | `6.62 h` asleep (`23:05 → 06:36`, 7.51h in-bed) | **`7.58 h`** (`23:05 → 06:40`, quiet 0.97) | Partial-sync tail persisted with `sleepDurationReliable: true`; subsequent full archive never repaired non-edited `< 2.5 h` fragments |
| **2026-12-04** | **`0.0 h`** (`sleepDurationReliable: false`, full `23:50 → 06:59` bounds!) | `6.37 h` asleep (`23:53 → 06:59`, 7.15h in-bed) | **`6.17 h`** (`23:50 → 01:18` + `02:16 → 06:58`) | `replacesSleep` only checked `fresh.sleepDurationReliable != nil` (not `== true`), allowing an incomplete `0.0 h` pass to persist without subsequent complete-night repair |

### Production Fix (`ios/Strap/Analysis/CaptureAnalysis.swift`)
1. Bumped `DayContext.sleepRepairRecipe = 1` to invalidate broken/truncated sleep checkpoints on next recalculation without touching manually edited nights.
2. Hardened `DailyAnalysis.replacesSleep`:
   - Never allows an unreliable or zero-hour `fresh` row to overwrite a previously reliable `previous` night (unless `isEdited == true`).
   - Prevents `upgradeReconcile` / rolling-window partial syncs from overwriting a reliable `>= 3 h` overnight sleep with a `< 2.5 h` fragment unless `[coverageStart, coverageEnd]` provably covers the entire previous sleep window.
   - Allows a complete, archive-covered night (`freshReliable && freshCovered`) to safely repair previously broken/zero-hour rows (`2026-12-04`) or non-edited truncated fragments (`< 2.5 h` replaced by `>= max(3.0 h, 2 * previous)`, repairing `2026-11-28` and `2026-12-03`) while strictly preserving `previousIsEdited == true`.

## 2. Priority 3 — Recovery Accuracy Impact (Zero Formula Changes)

Repairing just those 3 broken sleep records—without altering a single weight or constant in `Recovery.swift`—reduces 15-night Recovery MAE by **25%**:
- **Before repair (`n = 15`):** `MAE = 15.47`, `MedAE = 15.0`, `Bias = -0.8`
- **After 3-night sleep repair (`n = 15`):** **`MAE = 11.67`**, `MedAE = 14.0`, `Bias = +3.0`
- **Held-out (`n = 4`, `2026-12-07`–`2026-12-10`):** **`MAE = 5.64`**, `MedAE = 4.86`, `Bias = +5.02`

## 3. Priority 2, 4 & 5 — Shadow Analytics & Decisions
- **Sleep V5 (`PR #596`):** Remains **shadow-only**. No tuning against the already-inspected 6 held-out nights.
- **Shadow Cardiac & Training Analytics (`ios/Strap/Analysis/CardiacTrainingShadow.swift`, `whoop/cardiac_training_shadow.py`):**
  - **Baevsky Stress Index** (`SI = AMo / (2 * Mo * MxDMn)`, 50 ms bins, `>= 60` clean beats, `MxDMn >= 0.02 s`) — independent shadow stress reference alongside `StressEngineV3` (WHOOP CSV has zero stress measurements).
  - **Post-Workout HRR-60 / HRR-120** (Cole et al. 1999 *NEJM*; requires `>= 45 s` valid 1 Hz HR in first minute).
  - **Banister / Coggan CTL-ATL-TSB** (42d/7d EWMA, requires `>= 7` observed days).
