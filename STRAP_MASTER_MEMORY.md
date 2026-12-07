# STRAP Master Engineering Memory

Last initialized: 2026-12-06 (IST). This is a durable engineering handoff, not a substitute for source code, CI or private replay evidence.

## Mandatory start/end protocol

1. Read AGENTS.md, this file and docs/ALGORITHM_FREEZE.md before making changes.
2. Fetch latest main and active PR heads; statuses below are dated snapshots, not live status.
3. Identify overlapping files and the agent/PR responsible. Work in a separate branch; do not overwrite or duplicate another agent's active fix.
4. Preserve the evidence ledger. Do not downgrade a previously reported result to "never matched" simply because a different checkout or dataset cannot reproduce it. Distinguish historical report, independently verified replay, production integration, exact-build CI and hardware validation.
5. On completion, append a concise dated handoff: inspected SHA, changes, evidence, failures/blockers, PR/run links, outstanding acceptance checks. Update stale status rather than silently erasing prior findings. Use a coordinated docs change; never overwrite concurrent updates.
6. Do not commit private captures, personal golden results, health values, credentials or identifying device data. Keep those in the owner's private working environment. Reference a redacted regression identifier instead.

## Product intent

Local-first WHOOP-compatible iOS application, with reliable BLE history, physiological metrics, automatic sleep/activity detection, and consistent WHOOP-like UI. Correct measured results and provenance take precedence over visual parity. The user expects automatic operation, not repeated manual workarounds.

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


## Classification correctness handoff (2026-12-07 IST)

- Audited `c9ebda6626ad8a70894ae9a84acac088692b3539`, resumed
  `fix/sleep-classification-correctness` from `5ef3e32d`; remote checkpoint
  `87dae547c78f28668c7702e56892540724a6d6bd`. Draft
  [#516](https://github.com/ribhupanwar/whoop-mg-client/pull/516) targets #515's
  feature branch. No merge, main edit or #515 edit.
- Completed numerical V2 safeguards, conservative opt-in RR continuity and
  midrank ablations, explicit RR-pair retention diagnostics, replay gap counting
  and standalone replay build repair. Corrected obsolete Python gap/coverage
  behavior with regressions; no production V1 physiological tuning.
- Executed: 117 native Swift tests pass; 21 V1 fixture outputs and original trace
  fields exactly match reference; Python suite 861 tests OK (2 skips, 7 expected
  failures). Swift/Python label agreement is only 17/21 fixtures, not full parity.
  Actual replay wrapper executes all 21 variants and conserves duration.
- Public Sleep-Accel files inspected with checksum verification: signal cadence
  is incompatible with unchanged observed-HR coverage gates. Offline participant-
  independent evaluator implemented/tested; no PSG accuracy claim. No private
  hardware captures or reachable PC bridge available for independent replay.
- Owner now explicitly wants an independent standalone STRAP app, its own
  calculations/design and direct band data. Matching or copying the official
  app is not the accuracy target; this clarification supersedes earlier visual-
  parity assumptions for new work. Scientific validity remains required.
- A separate worker owns `fix/sleep-recording-reliability`. Tested duplicate
  detector/timezone/respiration candidates are preserved as research patches
  and evidence, not applied again in #516. Coordinate via
  `docs/handoff/INDEPENDENT_RELIABILITY_REVIEW.md`.
- Full progress, reproduction, source references and current CI observations:
  `docs/handoff/SLEEP_CLASSIFICATION_CORRECTNESS_HANDOFF.md`. Exact-head iOS,
  watch, IPA and six-platform protocol completion must be checked before any
  integration; Linux tests are not device acceptance.
