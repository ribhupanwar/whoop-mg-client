# V35 — WHOOP `5.78.0 → 5.83.0 → 5.84.0` IPA Delta, New `5.84.0` Feature Architecture & STRAP Gap Matrix (`2027-01-01`)

> **Scope & Safety:** Authorized offline, read-only inventory and differential analysis of locally retained WHOOP iOS IPAs (`5.78.0`, `5.83.0`, `5.84.0`). **Excluded:** auth, MFA, subscriptions, Stripe/payments, DRM, private API access, credentials, proprietary model weights, and Russian localization. Zero personal sensor data exported. Protected algorithms (`docs/ALGORITHM_FREEZE.md`) untouched.

## 1. Verified Local Artifact Inventory (P0)

| Artifact | Version / Build | Size (Bytes) | SHA-256 | Local Status |
| --- | --- | ---: | --- | --- |
| `com.whoop.iphone_5.78.0.decrypted.ipa` | `5.78.0` / `772673` | `326,369,964` | `B920845500F53EA54F79F55C7A630AF384DCA1FE4A3634F5765FC08F77AD96FC` | Present (`C:\Users\ribhu\`) |
| `WHOOP_5.83.0_decrypted.ipa` | `5.83.0` / `805928` | `297,278,044` | `A75FBE2FFAAB652472780369522724D3E5EBF04732675EBF7ED4ABE6F1EBA1B7` | Present (`C:\STRAP-MCP\diagnostics\`) + Ghidra `WHOOP_5.83.0.rep` |
| `WHOOP_5.84.0_decrypted.ipa` | `5.84.0` / `817582` | `304,463,304` | `7384D1D0D72C641DFD4DDE4D4D6330A7D883FD4F8E96364A37C2893228F11151` | Present (`C:\STRAP-MCP\diagnostics\`) |
| Android `com.whoop.android` `5.483.0` APK | `5.483.0` / `709799` | — | — | **ABSENT locally** (checked `C:\STRAP-MCP`, `Downloads`, `Desktop`, `D:\`–`G:\`); prior DEX docs retained on `origin/main` |

### Cross-Version Asset & Binary Summary
- Main `Whoop` ARM64 binary: `208,052,192 B` (`5.78.0`) → `218,610,240 B` (`5.83.0`) → **`225,134,592 B` (`5.84.0`, `+6,524,352 B` vs `5.83.0`)**.
- Frameworks: identical (`18` frameworks across all three versions; `0` added/removed).
- Bundles: `129` (`5.83.0`) → `128` (`5.84.0`, removed `WhoopFindMy_WhoopFindMy.bundle`).
- CoreML models: **all `4` identical** across `5.78.0`, `5.83.0`, and `5.84.0` (`ActivityClassifier`, `ActivityClassifierEnterprise`, `RepDetector`, `RepDetectorEnterprise`).
- Non-media asset diff `5.78.0 → 5.83.0`: `0` added, `0` removed.
- Non-media asset diff `5.83.0 → 5.84.0`: added `HandStillExercises.json` (`346` items), `ProxyExercises.json` (`281` keys; ranked proxy list lengths: **`1: 34`, `2: 61`, `3: 186`**), and `WhoopWidgetExtension/.../WhoopCalendar.bundle/Info.plist`; removed `WhoopFindMy.bundle/Info.plist`.
- CoreData `.mom`: `21` files in both `5.83.0` and `5.84.0`.

## 2. `GENUINELY_NEW` `WHOOP 5.84.0` Capabilities vs `5.83.0` (Zero Prior Hits on `origin/main`)

Binary identifier diff (`32,198` → `32,701` physio-keyword identifiers; `590` new in `5.84.0`) + English `.strings` diff (`96` new keys):

| Capability (`5.84.0` Module / Symbol) | Verified Client Semantics (`5.84.0` Binary / `.strings`) | Local vs Server | STRAP Status (`origin/main`) |
| --- | --- | --- | --- |
| **`MinimumRepThreshold`** (`WhoopStrengthWorkout`) | Default **`3` reps**; suppresses accidental triggers (drinking water, bending over mistaken for curls/deadlifts). Allows `1–2` reps for 1RM/2RM with higher false positives. | On-device auto-detect gate | **`ALREADY_IMPLEMENTED`** — `GymExerciseIntelligence.swift:1534` already defaults to `minRepsPerSet: Int = 3`! (User-configurable `1–2` override is absent.) |
| **`AutoDetectionMode`** (`Off` / `On` / **`Restricted`**) | `Restricted` mode *"only tracks and listens for upcoming exercises in your template"* — template-constrained candidate-set restriction during structured workouts. | On-device inference gate | **MISSING** — high-value clean-room opportunity for STRAP Strength Trainer |
| **`StrengthWorkout.RPE`** (`1–10` RIR-anchored) | `10` = `0` RIR, `9` = `~1` RIR, `8` = `1` RIR, `7` = `~1–2` RIR, `6` = `2–3` RIR, `5` = `4+` RIR, `4` = many more reps. | On-device UI/log input | **MISSING** — clean additive metadata (non-protected) |
| **`ExerciseMultiplier` & `PerSide` logging** | Per-side reps/weight hints (*"Enter reps per side, not the combined total"*, *"weight of one piece of equipment"*). | On-device input/volume scaling | **MISSING** — prevents `2×` unilateral volume bugs |
| **`SetDetectedAlerter` & `RestAlertStep`** | Multi-channel (`Phone`, `Sound`, `WHOOP`) alerts for `Set detected`, `15 seconds left` (single alert), and `Last 3 seconds` rest countdown. | On-device workout UX | **MISSING** |
| **`LiveStepsSessionGate` & `LiveStepsDisplaySampler`** (`WhoopTrackActivity`) | Live step-streaming eligibility/session gate with explicit hardware-unknown timeout (*"Live steps strap hardware still unknown at the timeout"*), separate from historical `R18 stepCounter`. | On-device BLE session gate | **MISSING** (historical steps remain protected) |
| **`ActivityOptimalStrainStore` / `StartActivityStrainResponse` / `StartActivitySleepData`** | Local snapshot cache of server-provided optimal strain range and sleep summary shown on Start Activity. | **Server-provided DTO cache** (NOT local formula) | Out of scope (no server backend) |
| **`SleepStageAnnotationCard` & `nap_hr_metrics`** (`SleepDetailsStateMapper`) | Client rendering of `nap_hr_metrics` carousel (logs `"failed to reduce"` if malformed) and stage annotation cards. | **Server/UI rendering** | Informational only |
| **`StickyCalibratingRecoveryViewState`** & `HealthspanAutoScroll` | UI state for calibrating recovery & healthspan onboarding scroll. | UI only | Informational only |

## 3. Practical Next Targets (V36+ Actionable Clean-Room Work)
1. **P2 — `AutoDetectionMode.restricted` (template-constrained candidate restriction):** Evaluate on existing local strength/RecoFit/MM-Fit datasets whether restricting the exercise classifier to a workout template's upcoming exercises measurably reduces confusion and improves top-1 accuracy (pure additive Python/Swift research, zero protected metrics touched).
2. **P2 — Configurable `minimumRepThreshold` (`1..5`, default `3`):** Confirm STRAP's `GymExerciseIntelligence.swift:1534` behavior on `1–2`-rep sets vs `>= 3` false-positive suppression.
3. **P1/P7 — Deep `5.84.0` Swift-module census (`WhoopStrengthWorkout`, `WhoopTrackActivity`, `WhoopSleepCoach`, `WhoopHealth`):** Inspect `StrengthWorkoutDetectionMoments` & `LiveStepsDisplaySampler` for any additional clean-room state-machine rules (without exporting proprietary code/weights).
