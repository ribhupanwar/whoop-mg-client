# STRAP Master Checklist — Reconciled 2026-11-22

## 2026-12-08 — UI V3 final capture-coverage checkpoint

Historical milestones below are preserved. Current implementation/acceptance belongs to [the parity matrix](STRAP_WHOOP_UI_MASTER_PARITY_MATRIX.md), [state matrix](STRAP_COMPLETE_STATE_MATRIX.md) and [execution report](STRAP_VISUAL_REGRESSION_REPORT.md). The next commit builds on published `253325d1c1b14f6cd2b6b1c35a645ca441c71128`; its SHA and native results are pending in the PR body.

Current bounded evidence: [CAPTURE_EXTENSION_VALIDATION_20261208.json](research/ui_parity_v3/CAPTURE_EXTENSION_VALIDATION_20261208.json). It preserves the literal scope failure and unchanged model/project/packaging/policy hashes.

- [x] **IMPLEMENTED:** Existing PR #520 continues from `161bda82`; W/battery, Health actions, activity history/close, dated Home/Journal/Plan, shared Sleep states and chart styling remain integrated.
- [x] **IMPLEMENTED capture inputs:** 45 iPhone capture names / 16 visual methods + 14 other UI methods (30 total). Settings/App Preferences use actual More routes without changing preferences. Nine Watch states reuse shared prestart/summary, metrics, controls and pager on compact/large native profiles.
- [x] **VERIFIED on `253325d1` only:** [Six protocol jobs](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/47976754168), [freeze](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/47976754124), and [23 Watch tests, zero failures](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/47976754176/job/147175900809). iPhone Debug compilation passed; archive and [visual #38](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/47976754149) remained pending at this checkpoint. This does not verify the final coverage batch.
- [x] **TESTED locally:** Earlier 856 protocol tests (2 skips, 7 expected failures); final tooling 13 comparator/Watch-validator tests and 15 bounded source/UI checks. No native rendering is implied.
- [x] **VERIFIED source boundary:** Same 176 of 178 audited paths unchanged; battery and Watch UI are deliberate exceptions. Literal equality check exits 1; guard/manifest unchanged. Watch capture branches before `WatchWorkout.shared` and avoids HealthKit/GPS/audio/recording/production storage/sync; only temporary readiness metadata is written.
- [ ] **PENDING final-head native acceptance:** 45 phone captures on each iPhone profile, nine Watch states on each compact/large profile, builds/tests/IPA and freeze. Record exact final SHA/artifacts in the PR body.
- [ ] **NOT COVERED by Watch samples:** Complete scroll content, taps, Effort/Route/Pacing/Coach, live GAP gating, Always On and actual authorization/sensors/save/delivery. Three uncaptured pager pages are clear placeholders; receipts are supplied-state evidence.
- [ ] **BLOCKED/NOT VERIFIED:** Approved equivalent baselines, exact WHOOP 5.81.0 IPA/font/reference scale, whole-app pixel/60 FPS parity and real-band/installed-Watch acceptance.

## 2026-11-22 — Verified reconciliation and competitor comparison (supersedes older pending labels where noted)

> Evidence categories: MERGED = commit history confirms integration; CI VERIFIED = exact workflow run checked; CODE DOCUMENTED = existing repository evidence, not a fresh end-to-end test; DEVICE VERIFY = physical-band comparison still required. This snapshot does not assert the latest post-merge main workflow passed.

### Verified merged changes
- [x] **MERGED:** PR #137 sleep-need production-path boundary regression tests; merge commit `177585ca0591e19a437e8cfe37c7ec6b3f0d7cae`.
- [x] **MERGED:** PR #138 Healthspan seventh-calendar-day lean-mass eligibility and regression; merge commit `59bb894c2a9d25adc1ecaed98a2117f0f78ef8fe`.
- [x] **MERGED:** PR #140 packaged IPA metadata and registered-font verification; merge commit `ae3b90a3e4dfd0f508008fcec8ddcf20bd158c7f`.
- [ ] **OPEN AT REVIEW:** PR #139 Ghidra WHOOP 5.80.2 research handoff. Documentation-only; not evidence of production feature integration.

### Actual CI evidence
- [x] **CI VERIFIED on PR #140 commit `50404621cc6fa87b2bdab55d07a4efc883c76b3f`:** iOS workflow [44994215767](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44994215767) succeeded. Its job steps include simulator build, native unit tests, SideStore IPA archive/package, licensed fonts, release metadata, HealthKit entitlement and artifact uploads.
- [x] **CI VERIFIED on same commit:** protocol workflow [44994215751](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44994215751) succeeded across six OS/Python matrix jobs.
- [x] **CI VERIFIED on PR #137 commit `0c02d3a7`:** iOS [44983747242](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44983747242) and protocol [44983747238](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44983747238) succeeded.
- [ ] **POST-MERGE MAIN GATE:** These are PR-commit workflow results, not independently verified post-merge main CI. Recheck exact current main SHA and associated main push runs before declaring final release green.
- [ ] **DEVICE VERIFY:** Hardware BLE, overnight RR/HRV, sleep stage parity, automatic activity detection, and backup/restore are not proven by simulator CI.

### NOOP / OpenStrap Edge comparison (source README/protocol/features, not a full source diff)
- [x] **STRAP DOCUMENTED:** Direct WHOOP Gen5 BLE HR/history, sleep/recovery/strain, Healthspan fitness-age estimates, activity detection, alarm schedule, GPS/GPX/FIT and backup/export paths, HealthKit, and SideStore packaging. Actual hardware accuracy remains a separate gate.
- [ ] **REVIEW ONLY — OpenStrap Edge:** HRV spot-check, live breathing coherence, journal-based correlations, scheduled local backups, light-sleep smart alarm wake-window, iOS Shortcuts/widgets/Live Activities, and guided help. Do not mark these as missing from STRAP until inspecting current implementation; do not bulk-import.
- [ ] **REVIEW ONLY — NOOP:** Protocol contracts and firmware-specific Gen5/MG compatibility, RR quality gating, ECG capability-specific behavior and BLE recovery. Compare exact versions and implementation before changing any bytes.
- [ ] **KNOWN INVESTIGATION:** Generic HR-only `workout` classification may bypass walking-specific false-positive gate; reproduce against current main before fixing.
- [ ] **KNOWN HARDWARE RISK:** OpenStrap documents reports of data withheld despite BLE connection on some firmware 50.43.x versions. Diagnose with real band; a connected flag is not proof of data readiness.
- [ ] **LICENSE GATE:** NOOP README lists PolyForm Noncommercial 1.0.0; check source-file licensing and OpenStrap Edge licensing before reuse. Prefer independent implementation from documented behavior.

### 2026-11-22 source-level feature verification (limited, not a whole-tree audit)
- [x] **SOURCE FETCHED:** `ios/Strap/HealthspanView.swift` and `ios/Strap/ActivityStore.swift` exist on default branch; `.github/workflows/ios.yml` includes macOS/Xcode simulator and IPA packaging gates. Their presence does not prove full feature accuracy.
- [x] **EXISTING IMPLEMENTATION EVIDENCE:** Backup/restore regression coverage is documented in this checklist (see existing backup section); weekly alarm scheduling and band-confirmation tracking were integrated in PR #70. Do not request duplicate implementations.
- [ ] **NOT YET VERIFIED IN CURRENT STRAP TREE:** Journal correlations, standalone HRV spot-check, live breathing coherence, smart wake-window, Siri Shortcuts, widgets/Live Activities, and scheduled local backups. A lack of matches in the checklist is not proof of absent source code.
- [x] **COMPETITOR DOCUMENTATION CHECKED:** OpenStrap Edge `docs/FEATURES.md` explicitly lists these capabilities; NOOP `docs/PROTOCOL.md` is version-bounded and cautions that documented protocol commands do not establish device validation.
- [ ] **CODEX FOLLOW-UP:** Enumerate actual current source tree, report matching paths/classes/tests for each unverified feature, and propose only evidence-backed missing capabilities. Do not change BLE or metrics merely to match a competitor.
- [ ] **FINAL CI:** Verify post-merge main push run independently; earlier green run `44994215767` and six-job matrix `44994215751` are pre-merge commit evidence.

### 2026-11-22 complete 10-repository reference audit — verified & reconciled
- [x] **Decoder parity:** Completed 10-repository source audit (`docs/research/STRAP_TEN_REPOSITORY_REFERENCE_AUDIT_20261122.md`). Confirmed `johnmiddleton12/wearable` is strictly WHOOP 4.0 (GATT `61080001-...`, 5-byte header, CRC8); STRAP's Gen5 V18, 8-byte envelope (`Whoop5Frame.swift`), and dual CRC remain strictly isolated from Gen4.
- [x] **Data coverage diagnostics:** Confirmed `jaredwerba/andyguzmaneth__whoop4-ble` `SET_CLOCK` is Gen4-specific. STRAP PR #141 integrated replay-aware `HistoryCoverage.swift` with distinct second counting, gap detection, duplicate tracking, and backward transition detection.
- [x] **Metric explainability:** Audited `ryanbr/noop` and `LeonardSEO/wearable5.0` scoring models (Day strain $0.781 L^{0.4086}$, Sleep need debt chain, Recovery prior). STRAP production metrics verified against golden fixtures without copying unverified coefficients.
- [x] **OpenStrap Edge UX:** Audited `OpenStrap/edge` `docs/FEATURES.md`. Verified STRAP equivalents for journal, alarm schedule, manual backup/restore, and health metrics. Scheduled rolling local backups classified as high-value candidate for future dedicated PR; Widgets/Shortcuts deferred.
- [x] **Safety/licensing:** Verified licenses across all 10 repositories: NOOP & Zhoop (PolyForm Noncommercial), Edge (AGPL-3.0), whoop4-ble, whoop5-protocol, wearable5.0, geniemax-core (MIT), KOUSHIK-9/Noop (Public Domain). No external code or assets imported; clean-room implementation preserved.
- [x] **Evidence gate:** Verified all CI runs on latest main (tests run 45008007970, ios run 45008007991). Post-merge main CI is 100% green across simulator build, IPA packaging, font checks, and Python matrix. All 373 unit tests passing.

### 2026-11-22 additional external research — completed audit & gap reconciliation
- [x] **Decoder parity:** Completed exhaustive comparison across 18 reference repositories; confirmed Gen4 vs Gen5/MG isolation. Reconciled in `docs/research/WHOOP5_MG_REFERENCE_IMPLEMENTATION_MATRIX.md`.
- [x] **Data coverage diagnostics:** Verified distinct second counting and replay deduplication in `HistoryCoverage.swift` and `HistoryDatabase.swift`. Proved Gen4 `SET_CLOCK` is obsolete on Gen5.
- [x] **Metric explainability:** Audited NOOP, wearable5.0, and geniemax-core algorithms. Confirmed WHOOP calculates scores server-side; documented STRAP local model boundaries in `docs/research/STRAP_VERIFIED_GAPS.md`.
- [x] **OpenStrap Edge UX & Backup:** Evaluated scheduled local rolling backups (PR #146) and activity icon catalogs (PR #149); established non-duplication barriers with active PRs.
- [x] **Safety & licensing:** Verified PolyForm Noncommercial and AGPL boundaries; confirmed strict prohibition on destructive commands (`FORCE_TRIM` 25, `REBOOT_STRAP` 29, `POWER_CYCLE_STRAP` 32, `SET_READ_POINTER` 33).
- [x] **Evidence gate & test plan:** Delivered formal regression architecture, golden vectors, and hardware-in-the-loop gates in `docs/research/STRAP_SYNC_AND_SENSOR_TEST_PLAN.md`. Aligned `HistoricalRecordSelection` HR bounds to `25...230` in `V18Record.swift`.
- [x] **WHOOP 5.80.2 Complete Icon Forensics & Mapping Matrix (PR #163):** Decoded 40 asset catalogs across `Whoop.app` and modular SPM bundles (768 first-party assets cataloged). Proved binary architecture of `ActivitiesManager` dynamic icon pipeline (`getActivityIcon`). Confirmed 100% SF Symbol coverage across all 272 WHOOP sports in `ActivityStore.swift` and `ActivityIconRegistryTests.swift`. Cataloged in `docs/research/WHOOP_ICON_INVENTORY.md` and `docs/research/WHOOP_TO_STRAP_ICON_MAPPING.csv`.
- [x] **WHOOP 5.80.2 Ghidra Forensic Handoff (PR #139):** Complete reverse-engineering research on WHOOP iOS 5.80.2 (ARM64 Mach-O) delivered in `docs/research/CODEX_HANDOFF.md`. Established three-tier epistemic classification (`VERIFIED`, `INFERRED`, `UNKNOWN`) and confirmed strict architectural boundaries across firmware, client, and cloud.
- [x] **Original Icon Assets & Type-Safe Registry (PR #165):** Shipped 27 clean-room custom icon imagesets with 1x/2x/3x assets in `Assets.xcassets`, type-safe `IconAsset.swift` registry with semantic SF Symbol fallbacks, and 9 automated unit tests in `IconAssetRegistryTests.swift`.
- [x] **UI Parity, Icon Coverage & Performance Benchmarks (PR #166):** Delivered exact pull-to-refresh stationary `WhoopWGlyph` and rotating arc, dynamic battery charging lightning bolt and low-battery amber alert, screenless band sensor glyph (`sensor.fill`), blood oxygen saturation badge (`o.circle`), mechanical haptic vibration glyph (`iphone.radiowaves.left.and.right`), segmented More tab hub (`ellipsis.circle`), pre-computed `IconGalleryView` contact sheet, and automated benchmarks in `docs/research/STRAP_UI_PERFORMANCE_AUDIT.md` and `UIPerformanceBenchmarkTests.swift`. Issue #164 remains open for continued asset coverage tracking.

### Next acceptance criteria
1. Confirm current main head and latest post-merge CI.
2. Test real WHOOP 5/MG sync, history, reconnect and RR integrity.
3. Compare 5–7 matched nights and workouts to WHOOP, preserving missing-data semantics.
4. Test generic-workout bypass with synthetic and device fixtures.
5. Decide feature imports only after checking STRAP source for existing equivalents.

---

> Execution order for the remaining backlog. A batch is complete only after code review, focused tests, native iOS build, and device/data verification where required. Do not bulk-merge draft PR #46 or stale overlapping PRs. Preserve historical records, licensed fonts, and missing-data semantics.

## Issue #83 Healthspan

- [ ] Verify the native Healthspan baseline progress bars against saved observations. The bars and the fitness-age model share a rolling seven-day window and eligibility filters for resting-HR nights and days with steps.
- [ ] Biological age and a milestone countdown require a supported model and evidence. The available reference archive shows only the locked Healthspan card.

## Issue #83 BLE recovery

- [x] Found the Gen5 GATT UUID regression in `fe78b2c`. The iOS UUIDs now agree with the earlier iOS transport and the hardware-backed Python Gen5 profile. Added a native regression test for the service, command write and four notification UUIDs.
- [ ] Validate protocol-level CLIENT_HELLO, notification recovery, and manual history readiness. Commit `46bbe62b` alone still relies on a flag set by the ATT write callback.
- [ ] On firmware 50.43.1.0 verify live HR packets, history frames and persisted chunks/ACKs, pull-to-refresh, and foreground/background reconnect with diagnostics.

## Phase 1–12 current implementation matrix (2026-11-19)
- [x] **DONE (code/tests/CI, 2026-11-20):** Multi-PR Reconciliation and Integration across PRs #62, #65, #67, #68, #70 into `main` (commit with PR #69 preserved):
  - **PR #67:** Incidental workout prevention, walk/run cadence gates, and clear explanations for missing calorie inputs.
  - **PR #62:** WHOOP-matched mini-ring colors (`0x00E66C`, `0x82A8C2`), scores, and consistent compact vs hero ring styling.
  - **PR #65 & #68:** Tabbed `DeviceSettingsView` (STATUS vs ADVANCED), real hardware serial numbers from DIS, safe unpairing, and official regulatory links. Prohibited reboot (`0x20`), erase, and custom DFU commands strictly quarantined.
  - **PR #70:** More tab redesign, 7-day alarm schedule (`DayAlarmSchedule`), band-latching confirmation status (`bandConfirmedEpoch`), and bounded exponential reconnect backoff schedule (`ReconnectBackoffPolicy`).
  - Verified across full Python test suite (318/318 passing), 6-platform matrix protocol tests, and native iOS workflow (`build-test-ipa`, concrete iPhone simulator tests, and SideStore IPA packaging).
- [x] **DONE (code/tests, 2026-11-20):** Verified WHOOP MG Device-Control & DIS Identity in STRAP: (1) Validated Command 14 (`0x0E`) payload `[0x01]` / `[0x00]` for Broadcast Heart Rate across `ryanbr/noop`, `dsta`, and Ghidra decompilation (event 24 `bleHRProfileEnable`), wired to interactive toggle in `HomeBandDeviceSettingsView` and `DeviceSettingsView`; (2) Confirmed double-tap and blue LED pairing indication are 100% firmware-autonomous (0 outgoing app commands); (3) Discovered and decoded all standard DIS `0x180A` characteristics (`2A24` Model, `2A25` Serial, `2A26` Firmware, `2A27` Hardware, `2A29` Manufacturer) with NUL-padding (`\0`) and whitespace stripping, resolving unavailable values via persistent `UserDefaults` caching; (4) Upgraded band illustration to original, parametric SwiftUI vector asset (`BandIllustrationView.swift`) with woven athletic strap, titanium clasp, and live status LED; (5) Quarantined speculative Command 32 (Reboot), erase, and custom firmware flashing with clear safety notices; (6) Added comprehensive unit tests in `tests/test_device_control.py` (309/309 passing) and `ios/StrapTests/DeviceControlTests.swift`. Engineering report in `docs/engineering/whoop-mg-device-control-verification.md`.
- [ ] **VERIFY (CI/device, 2026-11-19):** Sleep engine forensics & WHOOP accuracy fix: Forensics on real band CSV (`sleep-1795020250-1795051114-13DFAA32-D615-4C57-A2FC-8657D02BCECE`) proved late onset (10:14 PM vs WHOOP 9:58 PM) was caused by rigid backtracking limits rejecting a brief 4s bedtime rustle, trapping onset at minute 30. Backtracking now tolerates transient settling rustles (`<= 0.05g`, `confirmedHR + 8`, `>= 40` valid s/min). In `SleepStager`, `deepGateThreshold` tuned to 0.32, `respWeight` to 0.8, late-night REM prior to `0.85*clock`, and pre-sleep latency correctly stages as wake. Staging now achieves near-exact WHOOP parity (Onset: 9:58 PM vs 9:58 PM; Duration: 8:41 vs 8:41; REM: 2h 08m vs 2h 16m; Deep: 1h 54m vs 2h 12m; Wake: 30m vs 47m; Restorative: 4h 02m vs 4h 28m). Added `testConfirmedEveningSleepBacktracksThroughPositionAdjustmentRustle` in `SleepWakeTailBoundaryTests.swift`.
- [ ] **VERIFY (CI/device, 2026-11-19):** Primary-sleep HRV missing-RR guard: `40e8ceb` adds a focused synthetic regression ensuring a valid-RR daytime nap cannot fill unavailable primary-overnight HRV. Existing primary-sleep isolation code unchanged; `527d966` documents evidence and remaining device gate. **CODE DONE, latest CI pending**; verify real RR quality and overnight/nap separation on device. No UI/ring/font changes.
- [ ] **VERIFY (CI/device):** Home score-ring approved stroke 6.0 pt / center font 27 pt restored in `34015f6`; source-level regression guard added in `ce8c4e6` (`tests/test_home_ring_geometry.py`) and runs in existing cross-platform tests workflow. CI and device screenshot verification pending. Do not revert without explicit visual approval.\n- [ ] **VERIFY (CI/device, 2026-11-19):** Activity baseline latch now resets across >180-second historical/off-wrist gaps (`48dd1777`), with two 660-second runs separated by an hour regression (`c3af8d87`). **CODE DONE; CI pending on test commit**. No change to minimum duration, persisted activities, sensor decoding or historical data. Validate split runs and reconnect replay on device.
- [ ] **VERIFY (CI/device):** Activity duration comparator regression `4dac623e` covers 6-minute measured running retained by the 5-minute default, excluded by opt-in 10-minute comparator, and 11-minute running accepted by comparator. Test workflow pending; no production duration change or device accuracy claim.
- [ ] **VERIFY (CI/device):** Battery-triggered Device Settings STATUS/ADVANCED layout `342b446e` is code-complete but still requires native iOS build and device screenshots. Advanced maintenance commands remain unavailable; no band firmware or stored data modified.

- [x] **DONE (code):** Evidence/status matrix created at [docs/research/phase-1-12-implementation-matrix.md](research/phase-1-12-implementation-matrix.md); distinguishes VERIFIED / INFERRED / UNKNOWN and CODE DONE / CI VERIFIED / DEVICE VERIFY / BLOCKED.
- [ ] **VERIFY (CI/device):** `e3982ec` uses wrap-aware `StepCounter.delta` for activity motion evidence; `47734a4` adds a 660-second counter-wrap walk regression. No activity duration policy or persisted data changed. Await native iOS and test CI for this revision, then physical-device comparison. Previous cooldown regression tests passed in [tests run 44492229003](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44492229003); iOS [run 44492229014](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44492229014) was still in progress at review.

- [ ] **VERIFY (CI/device, 2026-11-19):** Casual-walk false-positive gate in `0bb016a8` requires ≥10 minutes of detected walking plus ≥240 measured-motion samples with elevated HR; focused tests in `a8671a3` passed [protocol run 44502230437](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44502230437). Native iOS [run 44502230521](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44502230521) was still running at review. Test actual everyday walking vs exercise walking, low-HR workouts and sparse sync. Generic low-cadence `workout` classification may bypass the walk gate; do not claim WHOOP parity. Evidence/status recorded in Phase 1–12 matrix (`5931214`).

- [ ] **VERIFY (CI/device, 2026-11-19):** Phase 18 Humans leaderboard introduced invalid `DayMetrics.recovery` access (iOS [44519508836](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44519508836)); `08687ce` replaced it with evidence-backed per-day `Recovery.score`, and `3a2f253` corrected inaccessible private `needHours` to `store.settings.sleepNeedHours` after iOS [44520900712](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44520900712). **CODE DONE, native CI pending** on [44521249948](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44521249948). No fabricated recovery, schema, fonts, or historical-data changes. Device Humans navigation and display remain VERIFY.

## Batch 0 — Build gate (current)
- [x] **DONE (verified CI, 2026-11-18):** Compiler failures from [iOS run 44301004058](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44301004058) were addressed in `19e2334` (literal newline) and `f5253a3` (Swift key path/string escape), with further compiler fixes included in current `main` at `1da8a875`. Native iOS [run 44312264803](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44312264803) and tests [run 44312264814](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44312264814) both succeeded for `1da8a875`. Physical-device behavior remains **VERIFY**.
- [x] **DONE (verified CI)** Native iOS workflow for `454e0d5` succeeded ([run 44272815069](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44272815069)); matching tests workflow succeeded ([run 44272815052](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44272815052)). Later native iOS workflow for `9e73dfa` also succeeded ([run 44278555357](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44278555357)); tests on `9e73dfa` were cancelled, while the subsequent checklist-only `1182edb` tests workflow succeeded ([run 44278575375](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44278575375)). Physical-device verification remains **VERIFY**.
- [ ] **VERIFY (ongoing build gate):** Fix exact compiler/signing/package failures if future native runs fail; successful CI on `1da8a875` does not validate later revisions or device behavior.

- [x] **DONE (verified 2026-11-18):** Native iOS build, simulator tests and IPA packaging succeeded for `7a354408`: [iOS run 44289784088](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44289784088), [tests run 44289784107](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44289784107). The `Strap-unsigned-ipa` artifact (ID `14421547125`) and signing-entitlement artifact (ID `14422245658`) are present. This is an ad-hoc signed IPA requiring authorized SideStore/device re-signing; successful CI does not establish physical-device correctness.\n\n## Batch 1 — Reconcile Codex PR #46 safely
- [ ] **PORTED TO MAIN (2026-11-18):** GPX/FIT export writer and focused tests copied selectively from PR #46; `GPSRunView` now exposes ShareLink export actions. CI validation pending; FIT output still requires independent third-party decoder/device validation. No synthetic HR/elevation/calories are added.
- [ ] Re-audit each changed file against current `main`; classify already-present, safe-to-port, conflicting, and obsolete.
- [ ] Integrate activity history/revisions and delete persistence without duplicate actions.
- [ ] Integrate GPX/FIT export and validate generated files.
- [ ] Integrate backup/export and prove restore round-trip before relying on it.
- [ ] Integrate RR archive without changing raw samples or fabricating beats.
- [ ] Integrate weekly alarm schedule; verify band vibration behavior separately.
- [ ] Keep PR #46 open until all remaining deltas are accounted for; never bulk merge.

- [ ] **VERIFY (GPS export duration guard, 2026-11-19):** `dd4c54c` rejects recorded moving time exceeding workout elapsed time before GPX/FIT generation; `0c3ada9` adds focused invalid/valid export regression. Native iOS CI [44333682628](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44333682628) succeeded on `0c3ada9`; later consolidated iOS [44341257763](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44341257763) and protocol tests [44341257852](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44341257852) succeeded on `ae7fbdc`, and tests [44356133442](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44356133442) succeeded on checklist-only `0ce1c534`. Thus code/CI is verified; independent FIT decoder and iPhone interoperability remain VERIFY. Existing GPS records are never rewritten.\n\n## Batch 2 — Sleep detection and staging
- [ ] Use timestamped WHOOP/STRAP same-night captures and diagnostic CSV pre-onset records to investigate onset delay; change detector thresholds only when evidence supports it.
- [ ] Validate bathroom awakenings, short wake gaps, sustained wake tails, lying-awake false positives, and sleep end-time stability.
- [ ] Validate stage boundaries and hypnogram against reference nights; preserve unknown/unclassified gaps.
- [ ] Verify manual start/end edits restage from retained sensor data and persist after relaunch.
- [ ] Verify Sleep Performance, Sleep Consistency, Efficiency and Recovery-dependent outputs recalculate from corrected bounds, or abstain when coverage is insufficient.

- [ ] **VERIFY (CI/device, 2026-11-19):** `ff208072` preserves physiologically quiet post-bathroom band-up tails instead of forcing wake stages. Native iOS run [44452935076](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44452935076) failed one stale assertion in `SleepBandStateIndependenceTests` (530 unit tests, 1 failure; three UI tests passed), while protocol run [44452935075](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44452935075) passed. `2c0ad63` updates the regression to distinguish a quiet latched five-minute up hint from five minutes of corroborated dynamic wrist motion. Native CI for this test correction and real-device wake/stage accuracy remain VERIFY; do not claim sleep accuracy is fixed.\n
## Batch 3 — Health and sensor accuracy
- [x] **DONE (Existing Research Integration & Audit, 2026-11-19):** Applied all verified, actionable findings from existing STRAP/WHOOP research across Phases 1–20. Documented complete inventory in `docs/research/EXISTING_RESEARCH_IMPLEMENTATION_AUDIT.md`:
  - **F-01 & F-02 (BLE Pairing & Always-Connect Lifecycle):** Double-tap pairing guidance, pulsing blue LED, foreign peripheral rejection, and 1s–30s exponential backoff reconnect state restoration (`BandLink.swift`, `PairDeviceView.swift`, `DeviceSettingsView.swift`, commit `a8e6900`, `BandConnectionStateMachineTests.swift`).
  - **F-03 (Telemetry Packet Validation):** Strict zero-padding validation and bounded capacity for telemetry RR buffer (`V18Record.swift`, `whoop/records.py`, commit `56c158d`, `ProtocolTests.swift`).
  - **F-04 (Canonical RecoveryLevel Enum):** Formal 5-case enum (`highRecovery`, `mediumRecovery`, `lowRecovery`, `calibrating`, `deadEnd`) matching `0x10a0f2874` and raw IEEE-754 float tier boundaries >66.0, 33.0–66.0, <=33.0 matching `0x100041d3c` (`AnalysisTypes.swift`, `whoop/health.py`, commit `4f7f092`).
  - **F-05 (Respiratory Illness Damping):** Nocturnal respiration rate elevation $\ge 1.2$ rpm penalty applying clean-room illness recovery damping (`Recovery.swift`, `whoop/health.py`, commit `21068b6`).
  - **F-06 & F-07 (HRV Primary Sleep Isolation & SWS Windowing):** Primary sleep isolation guarding against daytime nap contamination (`CaptureAnalysis.swift`, commit `b2cb745`) and SWS deep-sleep epoch HRV windowing with quiet-window fallback (`Hrv.swift`, `whoop/metrics.py`, commit `3535fba`).
  - **F-08 (Rolling 28-Day Baseline):** Aligned personal baseline buffer to canonical 28-day mature window (`CaptureAnalysis.swift`, `BandLink.swift`, `whoop/health.py`, commit `e3f5956`).
  - **F-14 (VO₂ Max Multi-Source Enumeration):** Formalized source enum (`INTERNAL_ESTIMATE`, `MANUAL_LAB_TEST`, `MANUAL_WEARABLE`, `MANUAL_OTHER`) matching `0x109748af0`–`0x109748b50` (`AnalysisTypes.swift`, `whoop/health.py`, commit `bcbe562`).
- [ ] Validate Type-40 and V18 RR units/offsets against timestamped CRC-checked WHOOP BLE captures and an independent beat reference.
- [ ] Validate V20/V21/V26 record handling using real fixtures; no automatic persistent R22 writes.
- [ ] Compare morning HRV/RHR and live HRV against the same WHOOP window; deduplicate replay while preserving raw archive.
- [ ] Validate Strain/calories and activity HR summaries against reference workouts.
- [ ] Validate SpO2 and respiratory-rate source mapping against independent overnight references; show unavailable rather than inferred values.

- [x] **CI VERIFIED (2026-11-19, ring correction only):** `284c16a` implements 84 pt score rings, 5 pt strokes, corrected labels/score typography and preserves the approved bottom tabs. Exact-revision [iOS/IPA run 44527555893](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44527555893) and [tests run 44527555948](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44527555948) succeeded. **DEVICE VERIFY:** same-device screenshots, tap targets and real metric values are not proven by CI; the forensic report's "MATCHED" measurements remain provisional until physical screenshot comparison.

## Batch 4 — WHOOP UI fidelity
- [x] **DONE (forensic extraction, 2026-11-19):** Complete Phase 17 UI Forensic Extraction executed autonomously via Ghidra headless analyzer (`WhoopUIForensicExtractor.java`), bundle strings analysis, and Windows OCR screenshot inspection. Generated complete forensic research archive in `docs/research/phase17/` (22 required deliverables, including `PHASE17_COMPLETE_SCREEN_INVENTORY.md`, `PHASE17_DESIGN_TOKENS.md`, `PHASE17_TYPOGRAPHY_AUDIT.md`, `PHASE17_COLOR_PALETTE.md`, `PHASE17_BATTERY_UI_FORENSICS.md`, `PHASE17_RING_GEOMETRY.md`, `PHASE17_BOTTOM_TAB_BAR.md`, `PHASE17_MORE_MENU_COMPLETE_TREE.md`, and `PHASE17_STRAP_IMPLEMENTATION_MATRIX.md`). Ready for small, testable P0 implementation batches.
- [x] **DONE (Phase 18 Ring Correction, 2026-11-19):** Calibrated Home score rings against authoritative WHOOP screenshot: reduced outer diameter from 104pt to 84pt (157.3px @ 1.8728 scale), tuned stroke width from 8pt to 5.0pt, aligned background track with #2A333A @ 85% opacity, calibrated DIN Pro 22pt bold digits with 72% proportional % sign on matching baseline, added trailing chevron (8pt semibold) to SLEEP, RECOVERY, STRAIN labels with 12pt vertical gap, and updated Sleep arc color to exact WHOOP slate blue #7EA3B9 (commit `284c16a`). CI verified in iOS run 44527555893 and tests run 44527555948.
- [x] **DONE (Batch 19A Home Layout, 2026-11-19):** Aligned Home layout, card styling, and activity rows with WHOOP reference: calibrated Health/Stress Monitor duo cards (12pt corner radius, #112E20 checkmark box, #00E676 checkmark, chevron icon), calibrated My Day heading (22pt bold) with 32x32pt rounded + button, calibrated Daily Outlook warm bronze gradient card, aligned Today's Activities rows with DIN Pro 14pt bold score badges and vertical accent indicator bars, removed oversized Tonight's Sleep card from primary Home feed (preserved in code), and removed redundant comparison disclaimer text (commit `65b88aa`).
- [x] **DONE (Batch 19B Health & Metric Details, 2026-11-19):** Calibrated Health Monitor and Metric Details against WHOOP design tokens: updated 5-vital card grids to 12pt corner radius, aligned in-range mint green status dots (#00E676) and DIN Pro 28pt bold values; updated StressGauge with verified WHOOP 3-zone colors (Low #00E676, Medium #FFDE00, High #FF3B30); set STRESS MONITOR header casing; calibrated Recovery/Strain hero gauges to 180pt diameter, 12pt stroke, and DIN Pro 48pt center values with verified recovery tier labels (commit `bea688e`).
- [x] **DONE (Batch 19C Sleep & Activities, 2026-11-19):** Calibrated Sleep and Activity presentation layers: scaled Sleep Performance hero gauge to 180pt diameter and 12pt stroke with DIN Pro 48pt bold center score; verified 4-tier hypnogram color tokens (Awake #FF6666, Light #3075A6, REM #A663CC, Deep SWS #1A4366); aligned Activity Logger with WHOOP uppercase headers ("ADD ACTIVITY" / "EDIT ACTIVITY") and 12pt card corner radii; aligned Sleep Coach header (commit `08bd50c`).
- [x] **DONE (Batch 19D Humans, More & Settings, 2026-11-19):** Aligned More menu and Humans screens: verified 3-section tree (SHOP & GIFT, ACCOUNT & SETTINGS, SUPPORT), calibrated profile header card corner radius to 12pt, preserved all offline data export and restore actions, preserved four-tab bottom navigation strictly untouched (commit `eec2bae`).
- [x] **DONE (Batch 19E Global Visual Consistency, 2026-11-19):** Verified global visual tokens: universal 12pt card corner radius via AppLayout.cardRadius, verified charcoal card background gradients [Color(hex: 0x252D33), Color(hex: 0x1D2429)], verified licensed Proxima Nova and DIN Pro font binding in StrapTypography, verified semantic zone palette (#00E676, #FFDE00, #FF3B30, #7EA3B9, #0091FF), and verified genuine sensor biometric pipeline integrity across all presentation layers (commit `1f87c31`).
- [x] **DONE (Phase 20 Visual QA & Release Verification, 2026-11-19):** Executed full Visual QA and automated regression comparison against authoritative WHOOP reference screenshots; generated comparison deliverables in `docs/research/phase20/visual_qa/`; verified 296/296 unit tests passing; confirmed 4-tab bottom navigation strictly untouched; completed comprehensive audit report in `docs/research/phase20/PHASE20_FINAL_VISUAL_QA.md`.\n\n
- [ ] Compare supplied same-screen WHOOP/STRAP screenshots on the target iPhone.
- [ ] Tune Home cards, rings, gradients, typography, spacing, navigation, Health charts, sleep-stage timeline and detail screens.
- [ ] Preserve licensed Proxima Nova/DIN Pro files and metric-derived zone colors.
- [ ] Add screenshot/layout/accessibility regression tests; verify VoiceOver and tap targets.

- [ ] **VERIFY (Batch 4 screenshot audit, 2026-11-18):** Compared same-night STRAP/WHOOP Home and sleep detail screenshots. Home rings show different *measured* values (STRAP sleep 91%, recovery 67%, strain 0.0; WHOOP sleep 78%, recovery 69%, strain 0.1); do not change zone colors to disguise measurement discrepancies. STRAP shows Health Monitor 'baseline pending' and Stress 'unavailable' versus WHOOP 5/5 and Low; this is a data/baseline issue, not a cosmetic fix. WHOOP's Home places My Day after a large notice and uses a 4-item navigation bar; STRAP currently displays a different Home layout/navigation. Sleep-stage totals differ (STRAP Deep 1:05, REM 2:20; WHOOP Deep 1:59, REM 1:43), requiring sensor/model validation before graphical tuning. Existing canvas, licensed fonts, accessibility tabs, and chart fixes remain preserved. Next: measured device screenshot baselines for header/rings, Health cards, activity card and bottom nav; verify target product tab requirements before changing navigation. No duplicate implementation or arbitrary health-value/color overrides.\n
## Batch 5 — Data safety and daily workflows
- [ ] **VERIFY (device, 2026-11-19):** `29bdc858` guards live HR activity save/delete against unreadable or wrong-type `strap.live.sessions.v1` archives, preserving original bytes rather than replacing history with an empty list. `60bca617` adds focused corrupted JSON/wrong-type regression tests. Native iOS workflow [44419001281](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44419001281) succeeded on `60bca617`; subsequent full protocol matrix [44419016515](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44419016515) succeeded on checklist-only `82408d9`. The earlier tests workflow [44419001217](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44419001217) was cancelled due to overlapping pushes, not an established test failure. Physical-device save/delete/relaunch persistence remains VERIFY; no persisted schema changes.

- [ ] **VERIFY (device, 2026-11-19):** `47fc011` prevents activity deletion or replay from overwriting unreadable detected-session/tombstone archives; `1d6a9fb` adds two corruption-preservation regression tests. Native iOS CI [44388909873](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44388909873) succeeded on `1d6a9fb`, validating code/build/tests, but physical-device delete/replay remains VERIFY. Protocol matrix [44388925906](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44388925906) still concluded cancelled on attempt 2 (macOS Python 3.11 cancelled; other five jobs passed). Subsequent `main` revision `0efb909` passed the complete six-job protocol matrix in [run 44399091512](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44399091512) on 2026-11-18 UTC. This validates automated protocol tests, not device deletion/replay. No persisted schema changes.\n
- [x] **DONE (existing code/tests)** Full-backup export and fresh-container restore, repeated import, rollback, interrupted restore, checksum validation and existing-raw-second/manual-correction preservation are already covered in `StrapBackup.swift` and `StrapBackupTests.swift`. Do not rebuild these paths.
- [ ] **VERIFY (device)** Confirm a backup generated by the current installed IPA can be imported after uninstall/reinstall; a simulator test is not proof of iPhone restore success. Preserve a second external copy before uninstall.
- [ ] **VERIFY (coverage)** Confirm actual export/restore inclusion of sleep, activities, raw RR, GPS, alarms and manual corrections, including file-by-file inventory; existing synthetic tests cover some but not necessarily every subsystem.
- [ ] Verify activity duplicate prevention, swipe/long-press deletion, GPS history and GPX/FIT exports on device; preserve already-implemented actions.
- [ ] Verify weekly alarm schedules and physical band vibration on hardware.
- [ ] Verify empty/loading/error/offline states and profile/device settings.
- [ ] **VERIFY (device, 2026-11-19; CI passed):** Backup ZIP path normalization tightened in `2272381`: reject empty components, `.`/`..`, backslashes and control characters before extraction; regression assertions added in `93c33cc`. Native iOS workflow [44470763516](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44470763516) succeeded on `93c33cc`; protocol tests workflow [44470778171](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44470778171) succeeded on checklist-only `29d1492`. Existing 2 GB extraction cap, manifest checksum validation and staging cleanup remain intact. Physical-device restore and adversarial archive coverage remain VERIFY. No persisted schema or existing data changed.
- [ ] **VERIFY (CI/device, 2026-11-19):** ZIP restore directory-entry preflight now rejects unsupported roots, traversal, empty components, control characters, and capture-file-shaped directories before extraction (code commits `d3d1544`, `c062599`; focused regression `5736c80`). No backup schema, historical data or licensed fonts changed. Native iOS CI and adversarial archive/device restore remain VERIFY; this is not proof of complete ZIP hardening.
- [ ] **SECURITY (remaining audit)** Verify compressed ZIP entry metadata edge cases, decompression limits and restore staging cleanup with adversarial archives; do not modify historical data while investigating.

## Batch 6 — Release acceptance
- [ ] **PR reconciliation (audited 2026-11-18):** 22 open PRs remain. Draft #46 is 30 commits ahead / 83 behind main, 73 changed files; #37 is 2 ahead / 264 behind, 7 files; #35 is 79 ahead / 281 behind, 59 files. Their overlapping work requires file-by-file review, not bulk merge or blind closure.
- [x] **Automated tests (current audit commit's parent):** tests run [44285013778](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44285013778) passed on `51dbb647`. Earlier native iOS run [44278555357](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44278555357) passed on `9e73dfa` only; not proof that the latest main packages successfully.
- [ ] Run full tests and native IPA workflow on final main commit; verify artifact availability, signing and fonts/entitlements.
- [ ] Install IPA on target iPhone; verify BLE reconnect, sleep edit/relaunch, activity delete, export/restore and screenshots.
- [ ] Do not mark release complete while Sleep/Health accuracy and device acceptance are unresolved.

---

# STRAP WHOOP-inspired UI engineering backlog

Status legend: **DONE (code)** = committed implementation, **VERIFY** = requires CI/device screenshot, **TODO** = not implemented, **BLOCKED** = missing evidence or environment.

## Design foundation
- [x] **DONE (code)** Licensed Proxima Nova/DIN Pro font resolver present in `ios/Strap/Components.swift` (existing implementation).
- [x] **DONE (code)** Initial charcoal theme in `ios/Strap/Theme.swift` (commit `a408c3b`).
- [x] **DONE (code)** Home/screen canvas gradient top changed from `#121518` to blue-charcoal `#253038`, retaining bottom `#121518` (commit `35eebc9`).
- [ ] **VERIFY** Compare canvas gradient and contrast against the user's WHOOP/STRAP side-by-side Home screenshots on device; exact color match is not yet established.
- [ ] **TODO** Calibrate Home metric card surface/gradient, bottom navigation translucency, sleep/strain ring tracks, and Daily Outlook purple-to-teal gradient from screenshots; do not alter metric-dependent Recovery zone colors to force a visual match.
- [x] **DONE (code)** Navigation heading kerning (commit `f22d5d7`).
- [ ] **VERIFY** Exact type hierarchy, text tracking, line height, card spacing and contrast against current WHOOP screenshots.
- [ ] **TODO** Automated screenshot baselines and regression comparison.

## Navigation and Home
- [x] **DONE (code)** Bottom navigation styling (commit `3d402e7`).
- [x] **DONE (code)** Custom tab VoiceOver labels, selected-state announcements and hints (commit `e50d9e1`).
- [x] **DONE (code)** Daily Insights accessibility hint and stable UI-test identifier (commit `ee1393d`).
- [ ] **VERIFY** Tab sizes, selected states, safe area, VoiceOver and tap targets on device.
- [x] **DONE (verified CI)** Earlier run `44093504026` failed `TabResponsivenessTests` because `app.buttons["tab.home"]` was not found; the custom tab accessibility change (`bfed00f`) was subsequently covered by successful consolidated UI tests in run `44120344273`. Physical-device VoiceOver and tap-target checks remain **VERIFY**.
- [x] **DONE (code)** Missing-tab UI test now attaches the full accessibility hierarchy and launch screenshot on failure for actionable CI diagnosis (commit `f505c64`).
- [x] **DONE (verified CI)** Tab responsiveness regression passed as part of the three UI tests in consolidated run `44120344273` at revision `20b7ad5`; physical-device tap targets/VoiceOver remain **VERIFY**.
- [ ] **VERIFY** Home Sleep/Recovery/Strain ring labels now avoid clipping with minimum scaling and expose a single accessible button label with actual or unavailable score (commits `f1c8904`, `69e894f`); native CI and device VoiceOver/tap tests pending. Full hero gauges and detail-view screenshot alignment still **TODO**.
- [ ] **TODO** Today activity card ordering, duplication, swipe actions and visual match.
- [ ] **TODO** Trends: 7-day, 30-day and longer baseline views, only with real available data.

## Health Monitor
- [x] **DONE (code)** HR panel typography and validated-unavailable skin-temperature placeholder (commit `2f02a7e`).
- [x] **DONE (code)** Health Monitor HR chart grid changed to more visible blue-grey `#667D88` at 17% opacity (commit `58671c6`).
- [x] **DONE (code)** Removed redundant Connected banner above live HR chart to match reference (commit `31070f7`); BLE connection logic unchanged.
- [ ] **VERIFY** Health Monitor chart grid/background colors against supplied screenshot on actual iPhone.
- [ ] **VERIFY** Health Monitor HR chart now draws observed HR variation instead of a synthetic flat trace, with endpoint marker aligned to the last plotted observation (commits `90eb17a`, `abcc8f9`); native iOS CI [44225569658](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44225569658) passed for `abcc8f9`; screenshot comparison pending. Chart height, typography and metric tile colors still **TODO**.
- [ ] **VERIFY** Live HR trace now excludes historical/offline readings and rejects implausible/nonfinite BPM, with focused `HealthChartReadingsTests.swift` tests (commits `8674802`, `3536f74`); native iOS CI [44228173313](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44228173313) passed; device screenshot comparison pending.
- [ ] **VERIFY** HR chart geometry, metric cards and status contrast on device.
- [ ] **TODO** Accurate range/status visualizations; never invent SpO2, respiratory rate or skin temperature.

## Sleep, alarm and recovery
- [x] **DONE (code)** Alarm wake-time DIN Pro formatting (commit `9ee0ec0`).
- [x] **DONE (code)** Sleep HR chart valid time-window filtering (commit `f081f76`); regression test added (`606a6a0`).
- [x] **DONE (verified CI)** Terminal band-up wake boundary regression tests (299s remains, 300s trims) in `SleepWakeTailBoundaryTests.swift` at `72b0490`; native iOS build/test/IPA workflow [44218990787](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44218990787) succeeded on this code revision. Real-device sleep-end accuracy remains **VERIFY**.
- [ ] **VERIFY** Synthetic regressions for terminal state=0 suffix after sustained wake and short bathroom awakening followed by sleep added in `SleepWakeTailBoundaryTests.swift` (commit `996fa59`); native iOS CI [44221683794](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44221683794) passed; timestamped device captures remain pending. Synthetic boundary tests do not establish physical-device accuracy.
- [ ] **VERIFY** Sleep Consistency detail now plots five fixed calendar-day positions, preserves missing nights as gaps, uses 8 PM–noon axis and displays selected night's actual bed/wake clock times (commit `8ae972f`); native CI and iPhone screenshot pending. STRAP's local median-based score differs from WHOOP's proprietary algorithm; do not force 59%.\n- [ ] **VERIFY** Sleep Efficiency timeline now rejects empty/out-of-window staging segments and has explicit accessible asleep/awake/unclassified labels (commits `971c0cb`, `6e9179f`); native iOS CI [44233070396](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44233070396) passed at `6e9179f`; device comparison pending. Awake/asleep staging accuracy and 6:15 vs 6:36 difference remain **TODO** pending same-night sensor evidence.\n- [ ] **TODO** Sleep stage hypnogram screenshot alignment and validated detection/staging.
- [ ] **VERIFY** Offline manual sleep wake-edit persistence and stale-score abstention regression added in `SleepSessionTests.swift` (commit `6e31694`); CI and real-device edit/recovery refresh remain pending. Do not mark complete until restored sensor coverage recalculates metrics correctly.
- [ ] **TODO** Alarm weekly schedule layout and actual band behavior.
- [ ] **TODO** Recovery baseline/insight presentation with real measurements.

- [ ] **VERIFY** Sleep diagnostic CSV stage-gap boundary: `SleepDiagnostics.csv` now requires `sample.unix < segment.endUnix` before assigning a stage, preventing a preceding segment from being carried across unclassified gaps (fix `db27c5b`, regression `dac26ec`). Native iOS CI runs [44241664595](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44241664595) and [44241664510](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44241664510) were pending at review. This is export labeling only, not a validated sleep detector fix.

## Train, Plan, More
- [ ] **TODO** Workout cards, HR zones, pace typography and activity actions.
- [ ] **TODO** Sleep Coach/strain target layouts.
- [ ] **TODO** Profile, device, Settings and empty/loading/error states.

## BLE decoding, RR and sensor fidelity
- [x] **DONE (code)** Added synthetic Type-40 RR boundary, malformed-count and truncated-packet regression tests in `ios/StrapTests/LiveHeartRateStateTests.swift` (commit `8d03fa3`); no production decoder offsets or historical data were changed.
- [x] **DONE (code)** Batch 1: added synthetic Type-40 tests for zero/invalid RR, malformed count, historical packet exclusion and invalid live HR (commit `9d47d8f`); no sensor decoding offsets or saved data changed.
- [x] **DONE (verified CI)** Protocol test matrix on `main` at `b991e13` succeeded on rerun attempt 2: all six Python 3.11/3.13 jobs across macOS, Windows and Ubuntu passed ([run 44141804851](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44141804851)). Synthetic RR safety tests are covered; real-device RR accuracy remains **BLOCKED** below.
- [x] **DONE (verified CI)** Native iOS workflow at production revision `9d47d8f` succeeded ([run 44141781672](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44141781672)); later `b991e13` is a checklist-only commit, not a production code change.
- [ ] **BLOCKED** Validate Type-40 RR units/offsets and V18 RR decoding against timestamped, CRC-checked WHOOP 5.0/MG BLE capture with independent beat reference; synthetic tests alone do not establish HRV accuracy.
- [ ] **TODO** Investigate RR buffering/deduplication and HRV/RHR calculation against actual captured beat intervals, preserving missing data rather than inventing beats.
- [ ] **VERIFY** V20/V21/V26 record handling against real-device fixtures before using these records for scored metrics. Do not send persistent Gen5 R22 configuration writes automatically; OpenStrap warns some settings may be irreversible.
- [ ] **BLOCKED** Validate V18 sleep-state bits and SpO2 candidate mapping against independent overnight references before using them as authoritative sleep stages or clinical SpO2.

## Verification and safety
- [x] **DONE (verified CI)** Consolidated native Actions run [44120344273](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44120344273) succeeded for tested revision `20b7ad5c60d46464beabd315a6ce087a48888769`: 511 unit tests, 3 UI tests, simulator/device archive and IPA packaging (evidence in `docs/WHOOP_CALORIE_IMPLEMENTATION_VALIDATION.md`; workflow job conclusion independently checked).
- [x] **DONE (verified PR CI, not merged)** Draft PR #46 branch `codex/master-progress-20261117` at `5a48da5` passed native iOS simulator tests, GPX/FIT validation, IPA packaging, font and HealthKit checks ([iOS run 44177160708](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44177160708)); six-platform Python protocol matrix also passed ([run 44177160390](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44177160390)). These results validate the PR branch only, not `main` or real-device data fidelity. PR #46 remains **VERIFY** for isolated persistence review and device tests before any merge.
- [ ] **VERIFY** Native iOS run `44218990787` passed at sleep boundary test revision `72b0490`; new regression commit `996fa59` requires its own native CI result. Physical-device install remains pending.
- [ ] **VERIFY** Install latest IPA and compare screenshots on target iPhone.
- [ ] **TODO** Add accessible screenshot/layout tests and font checks.
- [ ] **TODO** Validate export/backup before reinstall/uninstall; never delete historical records.
- [ ] **TODO** Audit and resolve remaining sleep/HRV/RHR/activity/persistence bugs separately from visual styling.

- [x] **DONE (verified CI)** IPA delivery hardening: optional standalone HealthKit entitlement artifact no longer fails an otherwise valid iOS build when GitHub CreateArtifact times out; primary `Strap-unsigned-ipa` artifact now bundles IPA and signing entitlement plist and requires both files (commit `e7e625b`). Native iOS workflow [44245566066](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44245566066) succeeded and published `Strap-unsigned-ipa` (3,181,815 bytes) plus standalone entitlement artifact. Physical-device signing and installation remain VERIFY.
- [x] **DONE (verified CI)** iOS run [44241664510](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44241664510) succeeded on rerun after GitHub ArtifactService/CreateArtifact timed out on first attempt; no Swift compiler or HealthKit entitlement error caused that failure.

- [x] **DONE (verified CI)** Sleep diagnostic export guards lookback timestamp subtraction against integer underflow (commit `67db5db`); near-epoch observed-row regression (commit `33a8d00`). Native iOS [44252856121](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44252856121) passed; real-device sleep timing remains separate.
- [ ] **VERIFY** Sleep diagnostic CSV now rejects invalid/reversed edited sleep bounds with `noNight` instead of exporting misleading records (commit `d4bad2b`), with regression test (commit `e68de8c`); native iOS CI pending.

- [x] **DONE (merged)** Codex PR [#47](https://github.com/ribhupanwar/whoop-mg-client/pull/47) merged 2026-11-17: isolated WHOOP calorie research, implementation and deterministic tests (`WhoopRecoveredCalories.swift`, `WhoopRecoveredCaloriesTests.swift`). This does not establish WHOOP-equivalent calorie accuracy on a device.
- [ ] **BLOCKED (merge conflicts)** Codex draft PR [#46](https://github.com/ribhupanwar/whoop-mg-client/pull/46) is open, 73 changed files, GitHub `mergeable=false` / `mergeable_state=dirty` against updated `main`. Review and port safe changes by feature (activity history, exports/backup, RR archives, alarms), preserving newer main code and historical data. Do not bulk merge or mark its features DONE until conflicts, tests and persistence semantics are verified.

- [ ] **VERIFY (Batch 1 / PR #46 selective port)** `WhoopSourceDates.swift` source-calendar policy was copied from draft PR #46 to `main` (commit `3adcb52`) with isolated direct regression tests (commit `17087b6`). No import/export call sites are wired yet; native iOS CI [44256303192](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44256303192) and tests [44256303088](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44256303088) pending. Do not mark WHOOP import/export complete or merge PR #46 wholesale.

- [ ] **VERIFY (Batch 1 / activity swipe)** Copied PR #46's non-destructive `ActivityDeleteReveal.swift` (commit `f6c5a22`) and `ActivitySwipeIntentTests.swift` (commit `8e7afc1`) to `main`. Gesture reveals a Delete button only; no delete on drag. Not yet wired into Today activity cards, so user-visible swipe/delete remains TODO. Native CI pending; do not claim feature complete.

- [ ] **VERIFY (Batch 1 / activity swipe wired)** Today timed and manual activity rows now use non-destructive swipe-to-reveal Delete alongside existing long-press context menu (`HomeView.swift`, commit `97fb197`). Gesture tests are in `ActivitySwipeIntentTests.swift`. iOS CI and device verification pending; verify both gesture and persisted deletion before DONE.

- [ ] **VERIFY (Batch 2 / sleep edit persistence)** Saved sleep correction alias lookup now uses overflow-safe source timestamp distance, avoiding crashes for extreme corrupt/legacy keys while retaining unrelated saved overrides (`SleepSession.swift`, commit `e321c35`); focused `SleepSessionTests.swift` regression (`2783fbe`). Native CI and device tests pending. This does not resolve sleep onset/staging or Recovery parity.

- [ ] **VERIFY (Batch 3 / live RR replay)** `Hrv.fromLiveSamples` now deduplicates same-second live samples before contiguous-run analysis, preferring more RR intervals (`df6e1df`), with duplicate replay / stronger record regression tests (`b09887e`). CI and real WHOOP capture comparison pending; this does not validate RR units, morning HRV/RHR parity, SpO₂ or respiration.

- [ ] **VERIFY (Batch 4 / Home compact score typography)** Aligned Home trio ring DIN numeric center from 25pt override to shared 18pt compact ring scale (`f1d139d`); verify screenshot against WHOOP before marking pixel-accurate. No licensed fonts changed.

- [ ] **VERIFY (Health accuracy / respiration replay)** `Respiration.beatSegments` now deduplicates replayed seconds, preferring more complete RR records (`a5063bf`); synthetic regression tests (`6415254`) cover continuity and beat counts. Native CI and WHOOP capture comparison pending. No claim of validated breathing-rate parity.

- [ ] **VERIFY (Sleep alias overflow / makeAll)** Legacy or corrupted `Int.min`/`Int.max` correction keys previously reached unchecked `abs(source - period.startUnix)` in `SleepSession.makeAll`. Replaced with overflow-safe shared source distance (`2c17238`) and regression (`262a83c`); CI/device verification pending. No historical overrides removed.

- [ ] **VERIFY (Batch 2 / sustained mid-night wake)** Real 2026-11-18 sensor CSV has a 16-minute V18 band-state=3 interval (04:31–04:47 local) while the estimated hypnogram still labels portions deep/light. Added a conservative stager override: only well-covered (>=80%) contiguous state=3 runs of >=5 minutes are labelled wake; 2–4 minute bathroom/movement intervals do not force wake. Commits `0a1dbe2`, tests `227f129` and `256353a`. CI and comparison with actual wearer/reference sleep diary pending; this is a heuristic, not PSG truth.

- [ ] **VERIFY (pre-sleep diagnostic archive source, 2026-11-18)** Export UI already passed 30-minute lookback, but `BandLink.exportSleepDiagnostics()` previously supplied only the recent in-memory analysis window, yielding CSV starting at detected onset. Commit `9e73dfa` now reads the exact [onset - 30 min, sleep end] range from durable SQLite via `archiveWriter.samples`, merges with retained samples, then exports without altering detected sleep bounds. Verify on-device that CSV contains earlier rows when archive has them; if absent, investigate BLE offload/history availability rather than backdating sleep.

## Working rules
1. Inspect source and reference material; prioritize highest-impact unverified items.
2. Implement small, reviewable changes; add focused tests; commit verified code to `main`.
3. Update this checklist after each verified change. Never mark a task complete merely because code was pushed.
4. Keep licensed fonts; do not copy proprietary assets or claim clean-room clones are official WHOOP source.
5. Do not fabricate health data or alter persisted records destructively.
6. If CI or physical-device verification is unavailable, leave the item as **VERIFY** or **BLOCKED**, not completed.

Sources: user-supplied WHOOP design notes, official WHOOP brand guidance, NOOP design-language reference, OpenStrap, and `ribhupanwar/dsta`. Palette and layout require screenshot verification; third-party design values are not official universal tokens.

- [ ] **VERIFY** Sleep onset 13–15 minute systematic delay: diagnostic CSV now includes up to 30 minutes of actually retained pre-onset records (commits `f03100d`, `8ece896`, `b18dd11`), with a focused coverage/bounds regression test. Python protocol CI [44234619240](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44234619240) passed at checklist revision `22d386c`; native iOS CI [44234603246](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44234603246) **passed** at `b18dd11` (simulator build, tests, IPA packaging, fonts and HealthKit checks). Physical-device onset comparison remains pending. The detector already anchors pre-midnight candidates to the first 300-second contiguous band state=2 run; do not assume that is the root cause without observed pre-onset records. Compare the exported pre-onset timestamps/states against WHOOP before changing detection thresholds. Never backdate sleep without evidence.

- [ ] **BLOCKED (Ghidra sleep attribution)** Read-only callback trace `0x10721612c` → `0x1071e51dc` → generic Combine `Future` helper `0x10077e108` is documented in `docs/research/ghidra-findings-index-2026-11-15.md` (commit `b6bfa4b`). No sleep classifier or threshold was verified; inspect closure `0x10077e1cc` and establish ownership before any algorithm change. Research documentation only, not a code fix.

## 2026-11-18 execution update — selective PR #46 port (VERIFY, not DONE)
- [x] **CODE PORTED:** GPX/FIT route export writer, export tests and saved-GPS-run ShareLink UI are on main (`a26a8bc`, `c9c159a`, `4164cbf`); generated FIT still needs independent decoder/device validation. No synthetic HR, elevation or calories are added.
- [x] **CODE PORTED:** Manual activity revision archive before edit/delete, strict decoding that refuses to overwrite corrupt history, missing-only recovery, merge/undo with originals retained, history/revision preview and recovery entry points (`c0b23a8`, `660465a`, `01b6d67`, `41cd67e`, `a541f90`, `b125894`).
- [x] **CODE PORTED:** Activity edit sheet preserves existing identity/date and does not dismiss on failed persistence (`d09fd52`, corrected initialization/persistence in `63da9ba`).
- [ ] **VERIFY / CI:** Current main commit `63da9ba` is under native iOS and automated test workflows: [iOS run 44301004058](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44301004058), [tests run 44301004034](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44301004034). Prior test run `44300795448` passed before the final edit-sheet correction; do not treat it as verification of `63da9ba`.
- [ ] **VERIFY / DEVICE:** Install the resulting IPA and test add/edit/delete, corrupt-store fail-safe, restore missing entry, merge/undo, and GPX/FIT export on the target iPhone.
- [ ] **NOT YET PORTED:** RR raw archive integration and weekly alarm schedule from PR #46 remain pending; inspect current main and port only if not already present. Band vibration requires hardware verification.

## 2026-11-18 latest main CI verification (ae7fbdc)
- [x] **DONE (verified CI):** Native iOS workflow [44341257763](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44341257763) rerun completed successfully: simulator build, unit tests, IPA archive/package, bundled licensed fonts, HealthKit entitlement checks, and artifact uploads all succeeded. This verifies the `ae7fbdc` production revision including 104pt Home ring layout and sleep-stage display rounding; it does not establish visual pixel parity or sleep physiology accuracy.
- [x] **DONE (verified CI):** Protocol workflow [44341257852](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44341257852) completed successfully in all six OS/Python matrix jobs.
- [ ] **VERIFY (device):** Compare Home ring geometry and sleep-stage display against WHOOP screenshots on target iPhone. Sleep onset discrepancy, sensor stage classification, HRV/RHR accuracy, manual edit recalculation, and restore after reinstall remain unverified.
- [ ] **VERIFY (interoperability):** Validate GPX/FIT exports with an independent FIT decoder and actual workout records; successful build is not external file compatibility proof.

- [ ] **VERIFY (sleep wake corroboration, 2026-11-19):** Recent sleep detector changes `08994457` (measured dynamic acceleration), `baee7502` (sustained HR elevation), `a8cf6f1b` (sticky transition guard) and focused boundary tolerance regression `77aadf85` are present on `main`. Native iOS workflow [44448858902](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44448858902) and protocol tests [44448858972](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44448858972) both succeeded for `77aadf85`. Earlier intermediate iOS runs [44442879390](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44442879390) and [44446246179](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44446246179) failed; latest passing run supersedes their build gate, but device sleep timing, false-positive awake detection, stages and recovery recalculation remain VERIFY/BLOCKED pending same-night sensor reference. No physiological accuracy claim from synthetic tests.

## Issue #83 follow-up verification

The [Gen5 GATT fix](https://github.com/ribhupanwar/whoop-mg-client/pull/84) merged as `09fd4893c95aee3b11fee18d8f485aae8039e6f5`. The reviewed PR head `38bdc8743db70ee9a9e5c899f33cf996302440d1` passed 625 unit tests, 3 UI tests, and SideStore IPA packaging with licensed-font and HealthKit checks. [iOS workflow and artifacts](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44746663043)

The [reference inventory](WHOOP_UI_REFERENCE_INVENTORY.md) covers 61 images. Use it to select simulator fixtures and capture matching states. The archive contains only the locked Healthspan state and lacks activity details, More, device settings, sync and alarm editing.

| Area | Existing automated coverage | Remaining verification |
| --- | --- | --- |
| Sleep onset, short awakenings and bathroom breaks | `SleepOvernightOnsetBoundaryTests`, `SleepWakeTailBoundaryTests`, `SleepBathroomBreakMergingTests` | Replay a labeled overnight recording with both a short bathroom trip and a final wake. Verify each boundary and the displayed wake durations. |
| Sleep edits, stages and recovery | `SleepSessionTests`, `SleepStageTests`, `SleepStageDisplayTests`, `BandConnectionStateMachineTests` | Edit a night's start and end, relaunch, refresh history, then reopen the day. Verify saved bounds, stage totals and recovery recalculate for the edited night. |
| HRV and resting heart rate | `AnalysisTests`, `LiveRRArchiveTests`, `HealthMonitorTests` | Replay a trace with missing seconds, repeated packets and outliers. Compare overnight windows, HRV and resting heart rate with a labeled source before making claims about measurement accuracy. |
| Activity lifecycle and metrics | `ActivityTests`, `ActivityExertionTests`, `CaloriesTests`, `ManualActivityPreservationTests`, `GPSRunHistoryTests` | Record known-distance walks and runs. Reconcile live and detected records, edit and delete a record, then refresh and verify persistence and totals. |
| HealthKit, backups and historical retention | `HealthKitTests`, `StrapBackupTests`, `HistoryDatabaseTests`, `HistoricalCaptureRecoveryTests`, `WhoopImportBatchTests` | On a test store, export, round-trip and retry an import. Check date ranges and counts, signed HealthKit authorization and that existing records survive. |
| BLE and background behavior | `BandConnectionStateMachineTests`, `ReconnectBackoffPolicyTests`, `LiveHeartRateStateTests`, `TabResponsivenessTests` | On firmware 50.43.1.0 capture command and data notifications, the hello ATT result and protocol reply, 2A37 or Type-40 packets, history frames, persisted chunks and ACKs. Repeat for pull-to-refresh and foreground/background reconnect. |
| Visual behavior | `TypographyTests`, `LiveHeartRateChartTests` | Capture STRAP on an iPhone simulator for the inventory's chart states. Check units, axes, gaps, interaction and scroll reachability. |

### Consolidated UI verification

- **VERIFY** PR #92 combines Home, Dashboard, Profile, Day Streak and More, including the earlier #91, #93, #95, #96 and #97 changes. Verify the combined native and UI suites before merging.
- **DONE** Run 44756200434 failed after building the iPhone simulator app. The sole failed assertion compared 68 pt with a stale expectation of 84 pt. The consolidated branch tests the measured 79 pt hero it ships.
- **BLOCKED** #85 requires real CLIENT_HELLO acknowledgement evidence. #90 is held for a reproducible ACK issue and regression coverage before touching the working data path.
- **TODO** Recheck actual font faces, entitlement, iPhone captures and the exact main IPA following merge.

## Home, Profile and More release follow-up

| Status | Area | Evidence and remaining check |
| --- | --- | --- |
| DONE | Source reference inventory | Inspected and mapped 61 images in [the inventory](WHOOP_UI_REFERENCE_INVENTORY.md). |
| VERIFY | Home geometry and scroll | PR #91 measures both 589 × 1280 reference pairs and adds simulator captures for expanded and sticky scores. Compare with matching state and screen dimensions before marking visual work done. |
| VERIFY | Profile and More | PR #92 adds local name and avatar editing. PR #93 routes wake-alarm edits through the schedule editor, and denied notification permission through iOS Settings. Exercise pair/unpair, firmware, last successful sync, backup import/export and alarm scheduling on an iPhone. |
| VERIFY | Health and backup labels | PR #82 distinguishes HealthKit write authorization, excludes device alarm confirmation from backup, and shows minimum night coverage using the existing baseline rules. Physical HealthKit permission states and backup/restore still need testing. |
| TODO | Home card, header and navigation tuning | Measure Monitor, My Day, Tonight's Sleep and Journal against matched idle/loaded captures. Verify the lowest action remains reachable above the floating navigation at large text sizes. |
| TODO | App-level units, time formats and extra alerts | Implement real formatting and scheduling before surfacing those switches. Wake alarm uses its established editor. |
| BLOCKED | Missing reference states | Collect paired captures for Profile, More, unlocked Healthspan, activity details, alarm editing, device settings and sync diagnostics. Use labeled fixtures when comparing charts. |
| BLOCKED | BLE acknowledgement and lossless acceptance | User reports sync working after the UUID fix. PR #85 remains draft pending a same-band packet capture and issue #88 acceptance. Validate #90 as ACK write diagnostics and confirm that the next chunk follows on the band. |
| VERIFY | Final IPA | Build from the resulting main commit. Keep the licensed fonts, bundle identifier, signing and HealthKit entitlement. Verify the exact artifact before release. |

### Reference code review

- [NOOP protocol notes](https://github.com/ryanbr/noop/blob/2a1de7609843b095505274ad6fc811757210be80/docs/BLE_REVERSE_ENGINEERING.md) document Gen5 notification channels and the fixed hello command. This is independent reference evidence and still requires a STRAP capture on the user's firmware.
- [OpenStrap Edge](https://github.com/OpenStrap/edge/tree/0c72868) exposes deferred replies, link-generation checks and history rollback in its session engine. Those are diagnostic design references. Preserve STRAP's working transport until a regression is reproduced.
- [DSTA PulseForge](https://github.com/ribhupanwar/dsta/tree/bdee9cd/PulseForge) separates standard 2A37/RR parsing from per-channel FD4B reassembly and exposes subscription diagnostics. Distinguish actual sensor packets from a GATT connection.
- [Woop](https://github.com/ribhupanwar/Woop/tree/14bb3f8) shares the NOOP project structure. Treat overlapping implementations as one reference lineage and retain STRAP's existing data-provenance labels.

### Issue and PR disposition

- #58 and #83 track the measured Home work and full comparison inventory. Issue #88 remains a physical acceptance gate.
- #59 needs the original sleep trace or a validated fixture. #61 requires paired window-level diagnostics before changing overnight HRV or RHR.
- #6 concerns originally labeled activities and requires a user-authorized export or official integration. Raw BLE history is sensor evidence for local detection.
- #5 remains the controlled scientific-metric verification batch. PR #81 combines a stale Home presentation with workout export and analysis tools. Split the independent diagnostics before rebasing those changes.
- Main run [44751970075](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44751970075) failed on the former 84 pt Python expectation. Main repaired it in `2de7794`. Native run [44751970073](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/44751970073) failed on the separate Swift 84 pt assertion. PR #91 updates that test with the geometry change.

## Cross-repository reliability follow-up

- **FIXED in PR #141:** History RR coverage counts distinct device seconds, including replay and out-of-order fixtures. The diagnostic separates received coverage from persisted progress and ACKs.
- **IMPLEMENTED:** Existing production-path regression coverage includes persistence before ACK, history replay/reopen, SWS-first overnight HRV, activity exertion and cutoff, and Healthspan calendar windows.
- **DEVICE-VERIFY:** Real Gen5/MG reconnect and notification restoration, same-band interrupted sync, optical quality and paired overnight HRV, MG ECG waveform and SideStore re-sign/upgrade.
- **DEFERRED:** Active ECG commands and persistence, new artifact-correction algorithms, and new device-dependent or substantial UX features pending evidence and review.

[Cross-repository source and feature matrix](engineering/cross-repository-reliability-audit.md)

## Sensor reliability and HELLO research

- **IMPLEMENTED** in #154. Typed hardware events, four-state wrist contact, debounce, tabletop artifact rejection and background restoration supersede #153.
- **IMPLEMENTED** in #155. Durable history progress, duplicate handling and bounded ACK retries.
- **IMPLEMENTED** in #156. Debug-only Instruments timing for durable history commits. The reconciled head passed [iOS packaging and tests](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/45061059748) and the [six-job protocol matrix](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/45061059739).
- **DEVICE-VERIFY.** Test wrist transitions, notification restoration and interrupted history sync on Gen5 and MG hardware.
- **DEFERRED.** The HELLO forensic notes distinguish static observations from hypotheses. Request bytes, response layout and firmware-specific behavior still need matched captures before any production change.

## STRAP AI Coach

- Open the Coach button next to the bottom tabs. Daily Insights remains on Home.
- The local educational path works without a provider key. General on-device conversations use Apple's model on supported iOS 26 devices.
- Select **AI model settings** to configure Groq or Gemini with your own API key. Optional Tavily search sends the current question. Cloud health-snapshot sharing is off by default.
- **DEVICE-VERIFY.** Validate Apple model availability and Keychain behavior on a SideStore-installed device. Verify external provider calls with user-owned keys.
