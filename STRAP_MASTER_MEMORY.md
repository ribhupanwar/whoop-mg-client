# STRAP Master Engineering Memory

Last initialized: 2026-12-06 (IST). This is a durable engineering handoff, not a substitute for source code, CI or private replay evidence.

## Health landing follow-up — 2026-12-08 IST

- The owner requested the Healthspan orb immediately on Health, and closer organic animation. See [Health landing notes](docs/research/ui_parity_v3/HEALTH_LANDING_ORB_20261208.md). The two obsolete Home ring source assertions are updated to the measured design, with native verification pending. Licensed font redistribution remains unresolved. No health algorithms changed.

## Owner native-size reference follow-up — 2026-12-08 IST

- New owner reference: 40 unique 1320 × 2868 PNGs. See [redacted geometry audit](docs/research/ui_parity_v3/OWNER_NATIVE_REFERENCE_20261208.md); personal imagery and values remain private. This follow-up changes only Home/detail presentation and associated tests, not algorithms or storage. Parent `a75f42e5037ffd13ef5b9318304f0aff59f5a8b6` had green protocol/freeze/iOS/Watch and two Watch captures, with phone visual jobs still running when inspected. New head must independently pass CI. No merge or full parity claim.

## Current UI acceptance checkpoint — 2026-12-08 IST

- Published predecessor: `253325d1c1b14f6cd2b6b1c35a645ca441c71128`, PR [#520](https://github.com/ribhupanwar/whoop-mg-client/pull/520), preserving the original `161bda82` evidence below. The final capture batch is not yet assigned a published SHA; its actual native results belong in the PR body after publication.
- Coverage source now defines **45 iPhone captures / 16 visual methods + 14 other UI methods (30 total)** and **nine Watch states on compact/large profiles**. Settings/App Preferences follow real More routes and read values only. Watch shares production prestart/summary, metrics, controls and pager; the DEBUG simulator entry/recovery guard branches before `WatchWorkout.shared`. No HealthKit/GPS/audio, production storage, Keychain, recorder/sync or packaging behavior is changed; only temporary capture readiness JSON is written.
- Watch evidence is partial top/lower scroll frames with three uncaptured clear pager pages. App receipts report sample inputs; no tap navigation, Effort/Route/Pacing/Coach, live GAP gate, Always On, real sensors or save/delivery acceptance is implied. Native images and manual review remain pending for this batch.
- Observed CI for `253325d1`: [all six protocol jobs succeeded](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/47976754168), [freeze succeeded](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/47976754124), and [Watch passed 23 tests with zero failures](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/47976754176/job/147175900809). iPhone Debug native compilation passed while archive and [phone visual #38](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/47976754149) remained pending at the recorded checkpoint. None certifies the next commit's Watch extraction or Settings tests.
- The final Watch lane reports 13/13 local comparator/validator tests (seven retained, six added), 15 bounded source/UI checks and syntax/manifest/isolation checks. The broad scope audit still has 176/178 unchanged paths and the two explicit battery/Watch UI exceptions; literal exit 1 is not relabeled success and no guard was weakened. Exact final-head CI, approved baselines, 5.81.0 IPA/font/reference measurements and hardware/Watch acceptance remain open. See [execution ledger](docs/STRAP_VISUAL_REGRESSION_REPORT.md).

Current capture counts, 13/15 local checks, literal scope result and unchanged model/project/packaging/policy hashes: [CAPTURE_EXTENSION_VALIDATION_20261208.json](docs/research/ui_parity_v3/CAPTURE_EXTENSION_VALIDATION_20261208.json).

## Retained research evidence follow-up — 2026-12-08 IST

- New opt-in CRC-verified research import uses retained local captures and the existing revision evidence table, with independent checkpoints and no changes to BLE commands, ACKs or physiological algorithms. The follow-up streams archived V20/V21/V22/V26 records through existing research analyzers and exports private per-capture feature summaries, without adding work to sleep publication. See [research import notes](docs/research/REVISION_EVIDENCE_CAPTURE_IMPORT_20261208.md). Native CI and actual retained-capture replay must still be executed; no acquisition or accuracy claim.

## Mandatory start/end protocol

1. Read AGENTS.md, this file and docs/ALGORITHM_FREEZE.md before making changes.
2. Fetch latest main and active PR heads; statuses below are dated snapshots, not live status.
3. Identify overlapping files and the agent/PR responsible. Work in a separate branch; do not overwrite or duplicate another agent's active fix.
4. Preserve the evidence ledger. Do not downgrade a previously reported result to "never matched" simply because a different checkout or dataset cannot reproduce it. Distinguish historical report, independently verified replay, production integration, exact-build CI and hardware validation.
5. On completion, append a concise dated handoff: inspected SHA, changes, evidence, failures/blockers, PR/run links, outstanding acceptance checks. Update stale status rather than silently erasing prior findings. Use a coordinated docs change; never overwrite concurrent updates.
6. Do not commit private captures, personal golden results, health values, credentials or identifying device data. Keep those in the owner's private working environment. Reference a redacted regression identifier instead.

## Product intent

Local-first, independent WHOOP-band-compatible iOS application, with reliable BLE history, physiological metrics, automatic sleep/activity detection, and STRAP's own consistent interface. On 2026-12-07 the owner clarified that they do not want a copied app or dependence on the official app. They do want similarly reliable measurements and nearby comparable results. Measure and explain agreement on retained observations; do not force agreement with offsets, fitted synthetic weights, or borrowed labels presented as independent truth. Correct measured results and provenance take precedence over visual parity. The user expects automatic operation, not repeated manual workarounds.

## P0 current regression: SLEEP-UPGRADE-20261206

- Owner reports Antigravity previously reproduced WHOOP-matched sleep start/end in an independent replay. This is **OWNER-REPORTED historical success**, not independently re-executed in this audit. Do not confuse it with a later agent's missing fixture.
- Installed IPA run [47623800441](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/47623800441): iOS and watch build/test jobs succeeded and iPhone IPA artifact existed (connector-verified). Owner observed incorrect sleep timing on Home, delayed automatic wake confirmation requiring manual End Sleep, and anomalous sleep score/partial morning metrics.
- A later V6 agent reported local SQLite files lacked the target night. Its inability to replay does not invalidate the earlier owner's reported matching replay. Locate the original private replay input and output; do not ask the owner to repeat already supplied facts.
- On inspected PR #502 head 5127d05554f4d0e43f90ed04fe404b1f4d6d8645, HomeView.sleepTimesText renders latestSleepSession.startUnix/endUnix; the card duration also reads latestSleepSession. The production BandLink patch includes stale-publication generation and retry protections. This does not establish the installed IPA includes those changes.
- Investigate exact installed build SHA, full durable-history input window, detector output, selection/retention, cache recipe, persistence, generation/revision and AppStore/SwiftUI publication. Distinguish detector defects from publication defects.
- Acceptance: on an upgrade preserving the existing database, the correct validated session appears automatically on the Home moon/card and analysis screens after available history is reconciled, with coherent sleep/recovery and no manual End Sleep/Save. If evidence is insufficient, show honest pending state. Reproduce exact production path and verify on device. Never hardcode expected times.

## PR snapshot / coordination (2026-12-06)

- [#502](https://github.com/ribhupanwar/whoop-mg-client/pull/502): sleep morning publication integrity. Inspected draft head 5127d05554f4d0e43f90ed04fe404b1f4d6d8645; BandLink changes present. Recheck current state before integration.
- [#503](https://github.com/ribhupanwar/whoop-mg-client/pull/503): connector reported merged.
- [#506](https://github.com/ribhupanwar/whoop-mg-client/pull/506): V6 consolidation. Head 9199df27d01cf7357756be89d18a3d043121616e. Protocol/freeze passed in supplied log, watch passed in connector, native iOS was running at inspection. Actual-night replay unavailable in that agent's local fixture.
- [#509](https://github.com/ribhupanwar/whoop-mg-client/pull/509): post-IPA reconciliation, head 941a17c402ca7700908675c5d433b192560d3a42. Draft, tests/freeze passed, iOS in progress at inspection. PR description includes build stamp, raw history preservation, cache recipe bump and reconciliation UI. Verify implementation and hardware acceptance before calling fixed.
- Agent assignments discussed with owner: Antigravity sleep replay/upgrade; Claude publication/integration; Codex V6 and regression; Nemotron independent read-only full UI pipeline audit; ChatGPT CI/coordination. These are coordination guidance, not locks; inspect live work before edits.

## Standing engineering gates

- AGENTS.md and algorithm freeze are authoritative. Preserve owner-approved protected algorithms and regression coverage. Evidence-based sleep changes follow ordinary review and retained-history replay per AGENTS.md; no unapproved threshold tuning to force parity.
- Required exact-head merge gates: non-draft, mergeable, six protocol jobs, iOS build/test/IPA, watch native build/test, algorithm freeze, relevant review and hardware/replay validation where applicable. Check head immediately before merge; batch only compatible passing PRs. Do not alter guards to manufacture green CI.
- Green CI establishes tested build behavior only; it is not proof of device accuracy. Report actual test scope, missing artifacts/fixtures and limitations.
- Priorities: automatic sleep finalization and first-launch reconciliation; consistent canonical session across Home/analysis/recovery; efficient bounded historical sync without data loss; reliable background reconnect; verified sensor decoding and honest availability; watch and activity reliability.
- UI audit: trace BLE -> durable history -> analysis -> canonical metric/session -> persistence -> BandLink -> AppStore -> SwiftUI. Check stale snapshots, identity, publisher order, day attribution and cache invalidation. Do not start a duplicate rewrite.

## Handoff template

- Date/time and agent:
- Base/head SHA and PR:
- Scope and overlapping work:
- Verified evidence (source/run/test links):
- Owner-reported or unverified evidence (redacted):
- Changes and regression tests:
- Remaining blockers / next action:
- Device acceptance status:

## Reliability work in progress (2026-12-07 IST)

- Base inspected: main `8d226f5c7a53ac6d262edb821a5755a4a39b8e09`. Isolated branch `fix/sleep-recording-reliability`; keep classification work in #515/#516 separate.
- Confirmed software regressions: qualifying short first nocturnal fragment blocked before merging; floating-point rejection at exact near-complete duration limits; exact-night lookup after a calendar change; respiratory reason lost between calculation and active UI; incorrect duration/window explanation. Changes and bounds are recorded in `docs/handoff/SLEEP_RELIABILITY_FIXES_2026_12_07.md`.
- Native Swift 6.0.3 Linux focused checks: 29 detector + 7 estimate + 15 vitals tests pass on the integrated source. These are documented source-level harnesses, not the complete app, hardware or PSG. Exact source hashes and before/after failures are in `tools/research/sleep_reliability/`.
- Sleep algorithm version advances to 15 for the detector change. Existing manual corrections, history retention, cache fingerprinting, quality gates and guard files remain relevant; retained-database upgrade acceptance is still outstanding.
- SpO2 remains an unvalidated candidate, not an implemented calibrated measurement. A general cause of every missing score or delayed device publication is not established without the affected records.
- Owner clarifies the earlier capture route was direct PC Bluetooth plus a Python script. The app Bridge option was not used. The owner will provide full data after this active run; attachment is unavailable while the assistant is running. Do not repeatedly request a bridge URL or another capture during this phase. See `docs/handoff/DIRECT_BAND_CAPTURE_ACCEPTANCE.md`.
- Keep this work draft pending exact-head CI and device/retained-night acceptance. No merge or release is represented by these local test results. Historical owner-reported WHOOP agreement above is preserved, not contradicted by absent local captures.

## Calibration and Recovery follow-through (2026-12-07 IST)

- Draft reliability PR is [#517](https://github.com/ribhupanwar/whoop-mg-client/pull/517), independent of #515/#516. Its initial published evidence head was `5da692107f6b3ddb1dff8a67560916fab212b9cc`; verify the live head and CI after this follow-up.
- Reproduced composed-path defects: correct recorded-timezone night selected and then rejected by a different scoring date; an earlier-key alias of the current physical night entering its own baseline. The new exact-night assessment and direct `DatedRecovery` input filter correct these without changing Recovery arithmetic. Legacy unknown bounds, saved-row precedence and pending publication remain protected.
- Readiness now shares the actual dated Recovery assessment: display baseline, eligible prior-day count and score inputs agree. Dashboard counts measured HRV/RHR prior days rather than every display/import row. Count comes from `baselineDays`, so the first eligible day does not disappear merely because variance needs two observations. Missing current measurements remain distinct from a missing historical baseline.
- `RecoveryNightBindingRegressionTests.swift`: predecessor17 applicable methods /22 failed assertions in8 methods; integrated21 methods pass. Four optional-session readiness methods are new-API candidate checks, not falsely comparable predecessor executions. Eight source-wiring checks pass. Evidence is in `tools/research/sleep_reliability/calibration/`; earlier51 native checks remain separately documented.
- No blanket elapsed-wear-time calibration gate was found for Sleep Performance or qualified nightly HRV/RHR/respiratory values. Persisted qualified history is reused; real owner-specific retention and firmware signal availability still need the retained capture. SpO2 remains unvalidated. A separate constant-log-HRV numerical edge is archived as synthetic evidence, with protected arithmetic unchanged.
- Keep draft; no merge, release, hardware accuracy or PSG result is asserted. The next installed-build acceptance must retain previously successful nights as well as reproduce the reported failures.

## UI artifact and current-day Strain follow-up (2026-12-07 IST)

- Parent source `c1cb5705` actual iPhone 17 Pro artifact exposed an empty-state fixture contaminated by saved design preview, metric-heading compression and a stress needle crossing its readout. Timeline selection was tested but captured before the tap. The targeted UI/test changes and exact artifact hash are in `docs/handoff/RELIABILITY_UI_AND_STRAIN_FOLLOWUP.md`; fresh Apple rendering is a separate acceptance gate.
- Home and AI Coach omitted the live Strain date check already present in widget/GPS paths. Exact-source native controlled scenarios reproduce yesterday's value appearing after midnight before a new HR packet. Two consumer guards correct that ownership; same-day maximum and physiological arithmetic are retained. Source runner/hashes and before/after results are in `tools/research/sleep_reliability/strain_readiness/`.
- The original red Actions jobs on #516/#517 had no runner and no steps. Retried protocol matrices passed; inspect the latest head for Apple builds. Do not substitute old green captures or IPA artifacts for the current revision.
- Additional source review confirms main measured SpO2 is deliberately nil while the raw candidate is retained; this is not an elapsed-wear-time unlock. Public packet/score implementations and patent components are research evidence, not validated replacement coefficients. The owner's full private-night data and earlier supplied app executable remain unresolved in this session's accessible files; preserve prior reported success and supplied-file history.

## UI parity continuation handoff (2026-12-08 IST; historical pre-publication checkpoint)

The following entry preserves the earlier 43-capture/15-method checkpoint, subsequently published as `253325d1`; the current coverage/status is above.

- Starting head: PR [#520](https://github.com/ribhupanwar/whoop-mg-client/pull/520), `161bda82ca8363c5f3e287c30e45ae2c7b9528c3`, on `feat/ui-pixel-parity-v3-max`; original base remains `b691b6aae15f76c8529c53ef4fc2ae1ae2729d79`. This handoff records the follow-up working tree. Publication SHA and exact-head iPhone/Watch/protocol/freeze/visual CI are **PENDING**; earlier green artifacts do not certify it.
- Implemented: independent continuous-fill battery/charging artwork and shared freshness expiry; complete W-before-circle refresh; shared detected/pending sleep-status presentation and isolated DEBUG galleries. Existing refresh completion and sleep action/lifecycle ownership are retained. See [battery/refresh evidence](docs/research/ui_parity_v3/BATTERY_REFRESH_FOLLOWUP.md).
- Implemented source fixes: Home selected-day score snapshots and matching Recovery/Strain/history routes, truthful latest-only section labels and working Discover More; Journal header bound to its saved draft key; Plan recorded-night/date labels and explicit unscheduled examples; accessible Health-card actions; visible prestart activity history and functioning close; Settings current/last battery and pairing guidance; truthful alarm notification copy. Five chart families adopt shared styling without changing coordinates, reduction or missing-data rules. Production Watch displayed GAP now shares the existing GPS-readiness gate with main pace; no recorder/calculation model change.
- Capture coverage is **43 named captures / 15 native test methods**, not successful renders or a completion percentage. Added native source covers date/geometry and navigation/state behavior; Apple execution and approved visual baselines remain pending. No production Watch UI-test target establishes stale-GAP rendering. Home/detail relative day offsets still require midnight/timezone-change acceptance while open.
- Preserve the old JSON checkpoint. Current bounded local evidence is in [FOLLOWUP_LOCAL_VALIDATION_20261208.json](docs/research/ui_parity_v3/FOLLOWUP_LOCAL_VALIDATION_20261208.json), including the parent-executed comparator **7/7**. [FOLLOWUP_SCOPE_PRESERVATION_20261208.json](docs/research/ui_parity_v3/FOLLOWUP_SCOPE_PRESERVATION_20261208.json) checks 178 paths: 176 unchanged and two deliberate presentation-only exceptions, `BandDeviceComponents.swift` and `StrapWatchApp.swift`. The literal broader read-only guard exits **1**, not pass; no guard was changed. Physiological/core algorithms, transport, storage/recorder models and WatchRunCore remain outside the UI edits. Do not claim every protected path is unchanged.
- [Reference continuation](docs/research/ui_parity_v3/CONTINUATION_REFERENCE_AUDIT_20261208.md) rechecks all eleven upstream pins, releases/PRs and accessible official/PixlPin/Mobbin evidence. Public newer/unversioned material does not prove WHOOP 5.81.0 parity. Exact requested IPA/resource/font inspection, original logical scale, matched animation measurements and approved same-profile baselines remain unresolved in accessible evidence; do not deny the owner's prior supplied-file history or import proprietary assets.
- Next acceptance: publish and inspect the same final head's native build/unit/UI captures, protocol/freeze results and IPA; review actual images/interactions on both iPhone profiles; test real-band charging/pairing/sync and installed Watch pages, GPS loss, pause/save/delivery. No merge, release, measured frame-rate result, complete pixel parity or hardware validation is asserted by this handoff.

## 2026-12-08 — private original typography

- Verified font metadata in cad1338d; local licensed TTF/OTF import, exact PostScript registration and active-face status added to App Preferences. No commercial font files in public IPA. On-device import/restart required; native CI and original-font visual acceptance pending. See docs/research/ui_parity_v3/PRIVATE_TYPOGRAPHY_20261208.md. No physiological changes.

## 2026-12-08 — STRAP accessibility and private font build

- Started from PR #520 head `77aa50b6b87188cad108284d9aa999e38ec86f2f`. The optional private iPhone build stages licensed faces outside the public project, repairs the two known historical PostScript records during staging, and verifies active faces through CoreText and UIKit. Commercial font bytes and personal reference captures stay outside the change.
- The floating navigation keeps the existing routes and gestures. Labels scale with Dynamic Type, the selected tab has a STRAP accent background, and Reduce Transparency uses a solid background. The tab responsiveness test checks that all five controls are hittable and at least 44 points in each direction.
- This follows the existing STRAP design independently of the styling work in stacked PR #523. Physical iPhone font rendering and IPA upgrade acceptance require the owner's signed private build. No physiological logic, sync or persistence was edited.

## 2026-12-08 — Reference calibration for PR #520

- Continued from `578f8ab559444f08c34d79e4323a1bc9bbc3b2b5`. The supplied Home and detail screenshots informed the floating four-tab capsule, the Coach-only layout on pushed metric detail routes, and Home's centered date control, streak, battery indicator, monitor cards and outlook surface. The 402 pt viewport uses an 11 pt outer navigation inset, a 12 pt gap and a 58 pt Coach control. The reference dimensions were normalized by viewport width.
- Extended the native fixture to record the date and tab geometry, require the centered date and exercise hiding and restoring the capsule on Sleep navigation. Raw owner screenshots and font binaries stay outside the commit. CI for the prior head passed on both phone profiles. Run the new head's full matrix and compare its new native captures before certifying this pass.
- The owner authorized reference matching in this pass. Licensed faces use the existing private build and import paths. Physical iPhone validation of that private configuration and exact motion or pixel acceptance remain open. The changed paths are presentation and capture tests.

## 2026-12-08 — retained revision coverage and vital alignment

- Extended research PR #521 to inventory all retained non-V18 versions, reuse strict R16/R17 ECG decoders, and preserve unresolved layouts as opaque. Added exact reference-night V18 temperature and three oxygen candidate comparisons against the owner's official physiological_cycles export. No new physiological calibration, sleep algorithm, BLE command or ACK behavior. Native and real replay validation pending; no merge while checks are incomplete. See docs/research/REVISION_EVIDENCE_CAPTURE_IMPORT_20261208.md.

## 2026-12-08 — automatic supplemental archive / acquisition diagnosis

- PR #521: closed captures are automatically indexed off the morning-score/ACK path; bounded foreground backlog and explicit all-retained replay; separate raw live-route archive, source-order dedup and strict decoder summaries. Start and enable response tracking is sequence-matched, with separate data-subscription status. No persistent firmware flags or new commands, no score arithmetic changes. Private historical V20/V21 observations confirm acquisition is possible; latest non-transmission cause still requires paired command and notification capture. Native CI and device verification pending. See docs/research/REVISION_EVIDENCE_CAPTURE_IMPORT_20261208.md.

## Recorded sensor window consumer follow-up — 2026-12-08 IST

- Main inspected: `b691b6aae15f76c8529c53ef4fc2ae1ae2729d79`. Resumes the existing work at `72cb42c45ba35ab68489578e7c27dc0737acb921`, three commits ahead of PR #521 head `1d38f3b9bb2c76502fa11226e6823a45ea6940e6`. Isolated branch `feat/recorded-sensor-window-consumers-20261208`; stacked on #521, not main. Coordinate the small research disclosure insertion with UI PR #520; do not duplicate its saved activity detail implementation. Sleep onset PR #524 remains separate.
- Expand the durable half-open header-time query to all retained non-V18 revisions. Reuse source-isolated existing analyzers, preserve opaque layouts, exclude conflicts from V21 full paired-motion evidence, and never pool duplicate sources. Partial scans do not publish motion results.
- Add read-only BandLink API, automatic refresh on newly indexed historical evidence, an exact-night recorded sensor evidence panel inside the existing Sleep research disclosure, and a 24-hour supplemental evidence field in activity replay JSON. This is usable measured/structural evidence in app consumers, not a change to clinical metrics, scoring, staging, or acquisition commands. Dedicated routes lacking a verified shared clock remain separately archived. Exact saved-activity detail connection remains pending #520 integration.
- Add synthetic native tests for all retained revisions, boundaries, read-only reopen, V21 conflict/partial blocks, source separation, cancellation and report round trip. Local container cannot resolve github.com or run iOS SwiftUI/Xcode; exact native CI and private retained capture replay pending. No private measurements committed. No merge authorization until review, exact-head CI, retained replay, and integration with prerequisite #521.

## Optical alignment and future-revision archival — 2026-12-08 IST

- PR #525 follow-up, inspected prior head `3beda6ee2048469a6ec279b4688199891b2a49b8`. Commits `a0fc624` (unknown revision archival/checkpoint replay), `a9b427a` (source-local optical comparison), `285b461` (synthetic optical tests), `6688d04` (Sleep evidence display), and `e21784c` (rollback regression).
- Preserve all CRC-verified historical Type 47 records with valid bounded header/length, including unknown revisions; keep unsupported status explicit. Version 3 research import checkpoint revisits retained captures without altering the BLE ACK frontier or canonical V18 history. Unknown sensor fields remain opaque.
- Within the selected half-open window, compare existing V20 12-second and V26 eight-second pulse candidates only when capture source, end record index, Unix second and Q15 phase match and both windows fit. Report paired difference and descriptive agreement within five bpm. This is cross-stream consistency, not independent reference validation or an HR replacement. Verify shared record identities on hardware before drawing conclusions.
- V22 tag 5 carries an earlier PIP record. Compare its copied 62-byte body against same-source V26 at the embedded second; exclude stale tail, classify absent/ambiguous/different twins, never count copies as independent pulse votes. Incomplete scans publish no alignment report. Added synthetic tests; exact-head native tests and retained capture validation not executed here.
- Ghidra MCP not exposed in this session. Need decompiled serializer/consumer evidence for dedicated Type 51/52 signedness, units, cadence, and clock; remaining opaque revision layouts and ECG gain/sample timing need similar evidence. Preserve existing scoring, staging, HRV, RHR, Recovery and steps. No private capture contents committed.

## 2026-12-08 — WHOOP 5.83.0 direct ingestion and live acquisition correction

- PR #525 canonical Type 51/52 decoder selects the binary-backed revision-one 24-byte inner header, exposes signed samples and Unix Q15 timestamps, and keeps incompatible legacy layout separate. Live BandLink, archived supplemental analysis and Python mirror use the same revision gate. Raw range words and sample-rate word remain uncalibrated. See docs/research/WHOOP_5830_IMU_R28_BINARY_EVIDENCE.md. Do not infer that static decoder support proves the device transmits the packet.
- PR #525 also adds exact-window V21/V18 motion alignment with full acceleration during gyro warmup, source-local conflict rejection, canonical record identity and bounded 30-second epochs; this is not a validated classifier replacement. Kimi's owner-forwarded report states zero genuine Type 51/52 or R28 in 40,469 CRC-valid frames; remaining files and command-response investigation are pending. That count was not independently replayed in this session.
- Old #525 head 90017ee protocol matrix failed on a single missing RawPipelineAudit test import (857 tests run, one error, 2 skipped, 7 expected failures on Ubuntu 3.11). Import corrected in ae41810. Native Watch build on 90017ee passed, iPhone test run was superseded; no full exact-head pass claimed. Follow-up 864bccc / 77cf2f7 / 760b6cd ensures historical Type 52, unrelated Type 43 and non-data-characteristic type bytes cannot satisfy a new live IMU producer attempt. Capture stop status separates live producer outcome from lifetime session coverage. Added regression tests; no command bytes, acquisition permissions, physiological arithmetic or ACK behavior changed.
- PR #521 and #524 had all four workflows pass at their existing exact heads, remain draft/unmerged. #526 (stacked on #524) schedules the existing bounded morning calculation immediately on first End Sleep and may refresh stale history with existing authenticated foreground sync guards/cooldown. Its protocol matrix and algorithm guard passed; native/visual/device latency acceptance pending at the last observation. No merging or production release without exact-head green checks, required review, retained-night validation, and owner authorization.
- UI branch #520 is assigned to Codex; do not modify it in parallel. Current container calls return ClientError; actual IPA/retained capture replay and new Ghidra disassembly are unavailable in this turn. Do not claim new binary discoveries or device validation without access.
