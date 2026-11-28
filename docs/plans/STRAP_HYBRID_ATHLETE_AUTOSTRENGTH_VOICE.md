# STRAP Hybrid Athlete / AutoStrength / Voice Coach — implementation contract

Status: foundation only; no automatic activity writes, exercise recognition, calorie model, voice assistant or Instagram export shipped by this branch.

## Scope
- Running, HYROX, obstacle-course racing and gym strength share a unified training calendar, without altering frozen sleep/HRV/RHR, BLE decoding or Healthspan calculations.
- Ingest WHOOP 5.0 IMU samples only after verifying units, axes, timestamp continuity and dynamic acceleration (gravity removed). The isolated StrengthRepDetector is an experimental movement-cycle counter, not a production exercise classifier.
- Never claim a named exercise without a validated wrist-specific classifier and confidence threshold. Never infer weight from wrist motion. Unknown movements remain unknown.
- Sets/reps require device-labeled gym sessions, human correction and validation across exercise types and wear positions. No autonomous workout saves until false-positive rate is measured.
- Calories are estimates from a separately validated HR/profile/duration pipeline, never from motion cycles alone. Show provenance and confidence.
- Provide a premium workout recap with duration, active/rest time, confirmed sets/reps, exercise labels, HR and estimated calories; 9:16 story and 4:5 feed export must be user-initiated with privacy controls.
- Build a free, offline-first hybrid coach with conservative deterministic programming: running progression, strength overload, HYROX stations, OCR grip/carries, rest and recovery. Never invent sensor values or claim medical advice.
- Add an opt-in bilingual voice interface using iOS speech recognition and speech synthesis, with explicit microphone permissions and visible listening state. Commands: start/pause/finish, next exercise, how many reps, what next, rest timer. Confirm destructive actions. Voice responses must use verified workout state; no fabricated rep counts.
- Preserve background audio behavior, battery life, accessibility reduce-motion, data exports, signing and existing app workflows.

## Validation gates
1. Unit tests for invalid, duplicate, sparse and timestamp-gap IMU samples, rep cadence, rest grouping and no false exercise labeling.
2. Real-device tests with ground-truth video and manual rep counts; stratify by exercise, wrist, machine, running crossover and sensor dropouts.
3. Record exercise-classification precision/recall, rep MAE, set F1, workout false starts, battery impact and latency before enabling automatic recording.
4. Run all six protocol matrix jobs, native build-test-ipa and algorithm-freeze. Keep this branch separate from ongoing sensor/UI PRs.

## Delivery stages
1. Isolated sensor foundation and tests.
2. Opt-in gym capture and corrected exercise journal.
3. Validated automatic exercise/rep/set detection and summaries.
4. Hybrid training planner and voice command layer.
5. Instagram-ready static/video recap export.

## Consolidated personal-athlete acceptance scope
- Single coordinated draft PR #351, with incremental reviewable commits; no competing branches or frozen algorithm edits. Recheck main and current head before changes.
- Personal goals: half marathon 1:45, longer-term 1:30, HYROX and Yoddha/OCR. Plan concurrent strength/endurance with recovery days and adjustable progression, not rigid prescriptions.
- Gym: editable exercise history, previous load/reps, personal records, progressive overload suggestions, unilateral sets, supersets, rest timer, active/elapsed time, muscle-group volume and clearly labeled estimated recovery. Manual weight entry; unknown sensor observations stay unknown.
- HYROX: configurable station order, distance, transitions, station timer and running splits; OCR grip/carry practice. Do not invent station completion from wrist motion.
- Coach: offline exercise library with licensed or original demonstrations, Hindi/Hinglish/English cues, AirPods audio routing, opt-in listening, rest countdown, next exercise and session-state questions. Optional local camera pose assessment with explicit consent; wrist-only cues limited to measured tempo and motion consistency. No claim of injury prevention or full-body form recognition.
- UI: live gym dashboard, editable workout summary, weekly/monthly comparisons, calendar, PRs, muscle map, shareable 9:16 and 4:5 recap; optional video export after static export works. Respect accessibility and privacy.
- Export: preserve merged #348 authorized Apple Health/WorkoutPort relay; verify background delivery on real device, offer FIT/TCX manual fallback. Never reuse third-party private OAuth credentials.
- Core operation must not require paid subscriptions or cloud inference. Clearly disclose unavailable features, estimates and platform limitations. Add feature flags, migration tests, battery/latency measurements and rollback path. Fix experimental rep detector cycle logic and add synthetic and real-device regression tests before connecting live capture. Do not mark draft ready or merge until required checks and acceptance gates pass; report any missing device evidence explicitly.

## Approved Hybrid navigation and endurance intelligence
- Dedicated center Hybrid tab: Home | Health | Hybrid | Community | More; preserve existing screens and accessibility. Include Auto Gym, Running, HYROX, Yoddha/OCR, Voice Coach, Training Plan, Progress and Share Studio. Use authorized HYROX branding only; otherwise neutral station icon.
- Implement independently validated equivalents inspired by Garmin, COROS, Polar and Stryd: training readiness, estimated energy reserve, acute/chronic load trends, aerobic/anaerobic training effect, endurance trends, race predictions, virtual pacer, terrain-aware pacing, fueling reminders and estimated running power only when inputs support it. Do not claim proprietary algorithm parity or invent sensor metrics.
- Running: adaptive 5K/10K/HM/FM plans, structured intervals with audio cues, race-specific splits, taper and calendar, threshold HR/pace estimates with confidence, cadence and stride estimates only with validated inputs, treadmill calibration, shoe mileage, route and lap summaries. Gate unsupported running dynamics (ground contact, vertical oscillation, power) rather than fabricate values. Preserve existing GPS recorder and export relay; validate background behavior. Make gel/hydration reminders configurable and non-prescriptive.
- Reuse existing workout and recovery data without changing frozen algorithms. Test pace units, GPS gaps, indoor/outdoor differences, paused intervals, audio interruption, export idempotency and migration. Prioritize reliable core features before experimental estimates. No mandatory subscription.

## Approved native Apple Watch companion
- Add a native SwiftUI watchOS companion target after inspecting existing Xcode project, signing and deployment configuration. Preserve iOS signing and SideStore workflows; verify actual watch installation feasibility separately, never assume sideloading the iPhone IPA installs its watch companion.
- Use HealthKit workout sessions and live workout builder for supported watch metrics, WatchConnectivity for reachable live state and queued durable synchronization. Support standalone offline recording, pause/resume/end, running splits, structured intervals, gym manual corrections, HYROX stations, haptic pace/rest/fueling alerts, and supported audio routing. Use platform-supported permissions and background execution only.
- Define explicit per-metric source provenance, stable workout UUIDs, idempotent imports, conflict resolution, retry and acknowledgements; avoid double counting overlapping WHOOP/Watch workouts, steps, calories and HR samples. Preserve WHOOP-derived recovery calculations and allow explicit workout source preference. Do not average incompatible HRV definitions or invent missing sensor values.
- Watch dashboard and supported complications: recovery, strain, steps, readiness, workout status with timestamps and stale indicators. Optional watch motion rep detection only after independent device validation; no automatic exercise claims without evidence.
- Add cross-device tests for offline recording, reconnect, duplicate/reordered messages, clock skew, overlapping workouts, permission denial, interrupted sessions and migration. Require watchOS build, simulator checks and physical watch validation in addition to existing iOS/protocol/freeze checks. Keep scope coordinated within #351; implementation is not complete until these gates pass.

## Approved proactive athlete intelligence additions
- Training overload indicators based on validated personal load trends, symptoms entered by the user and recovery context; never diagnose injury or claim predictive injury accuracy. Suggest conservative rest or professional assessment when appropriate.
- Opt-in local journal for sleep, nutrition, alcohol, soreness and training; report associations with sample sizes and uncertainty, not causation.
- Race Day Mode: configurable splits, pace, gel/hydration reminders and estimated finish time; Smart Recovery Coach: rest, mobility and easy-session suggestions.
- Running form trends limited to validated cadence, stride and available motion measurements. Hybrid Fitness Score must be transparent, reproducible, separately validated and never substitute for existing recovery metrics.
- Nutrition/hydration guidance with user-adjustable estimates and no mandatory dietary prescriptions.
- Automatic local backup with explicit retention, encryption using platform-supported protection, schema versioning, restore verification, and duplicate-safe import. Clearly disclose uninstall/device-loss limitations of local-only storage; offer user-controlled export.
- Sensor Quality Monitor: source provenance, coverage, stale readings, gaps, confidence and actionable diagnostics. Never silently fabricate missing data.
- Monthly Athlete Report: comparable training volume, endurance, strength, recovery and goal progress with missing-data flags and user-initiated sharing.
- Keep all additions within coordinated #351 scope, prioritize reliable core functionality, preserve frozen algorithms, and require tests and real-device evidence before enabling experimental features. Scope approval is not implementation completion.

## WatchOS visual acceptance
- Native watch-first dark interface, high-contrast typography, compact equal recovery rings, large glanceable pace/HR/reps/timers, consistent semantic colors, and minimal scrolling during workouts. Use system fonts and accessible Dynamic Type, reduce-motion, and always-on display behavior where supported.
- Distinct recovery dashboard, live running, strength, HYROX station and coach screens; Digital Crown navigation where appropriate, large touch targets, haptic confirmations, and clearly visible pause/end controls. Use authorized brand assets only. Show disconnected/stale/unknown values honestly. Verify layouts on supported small and large watch sizes, outdoor readability, and physical-device workout interaction. No decorative animation at the expense of battery or readability.

## Immediate delivery priority: installable Apple Watch running MVP
- Prioritize native watchOS target, signing/install feasibility and physical-device running MVP ahead of expanded Hybrid features. User hopes to use it on the Sunday morning run; do not promise a deadline without verified build and installation.
- Glanceable OLED running display, live GPS distance/pace/HR/time, optional configurable 4:59/km virtual pacer (not a mandatory training pace), kilometer splits, haptics, pause/resume/end, durable offline workout recording and idempotent HealthKit/phone sync. Use supported watch APIs and preserve existing iPhone recorder.
- Elite follow-up: adaptive workout pages, race ghost, Smart Stack and complications, morning briefing, accessible animated recap, voice coach and source-aware dual-sensor selection. No unvalidated metrics.
- Inspect signing and watch companion installation under user's SideStore/free Apple ID setup; document actual supported installation path and blockers. Require successful watchOS build and device install before calling it ready. Do not merge incomplete target or break iOS release.

## Running watch interaction acceptance
- Default live page: current pace, total distance, elapsed time, live HR and GPS quality. Swipe to performance page with average pace, splits, estimated calories, source-qualified strain and validated cadence; swipe to controls with pause/resume, finish confirmation and supported touch protection. Large readable metrics, supported always-on behavior, haptics for configurable kilometer splits, target pace and fueling. Preserve recording during page changes and screen dimming. Unknown or stale values visibly marked; no invented strain. Verify pause timing, accidental touches, offline save and reconnect on physical watch. This is a design requirement, not implemented functionality.
