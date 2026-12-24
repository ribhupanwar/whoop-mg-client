# STRAP Next-Generation Engineering Audit — 2026-12-23

- **Baseline `origin/main` SHA**: `9e40bf1c547787354ea2615dd4f0816fdcf59e73`
- **Host Environment**: Windows 11 (Git, GitHub CLI, Python 3.13, Node.js; no local `swift`/`rustc`/`cargo` compiler — native iOS/Watch verification runs on GitHub Actions macOS runners).
- **Local Privacy Rule**: No personal health data, device identifiers, raw captures, or credentials were uploaded to GitHub.

## 1. PR Reconciliation (#692–#699 and adjacent)

| PR | State | Summary | Deduplication Outcome |
| --- | --- | --- | --- |
| #692 | MERGED | Report history continuity and marker verification failures accurately | Already on `main`; reused |
| #693 | OPEN (draft) | Recover MG history across mixed R26/R18 timestamps and app relaunch | Kept untouched; all CI green; NOT duplicated |
| #694 | MERGED | Bound aggregate stage comparisons to overlapping sleep windows | Already on `main` |
| #695 | MERGED | Validate bounded wake confirmation and stage quality shadows | Already on `main` |
| #696 | MERGED | Immutable synthetic sleep parity and development staging ablations | Already on `main` |
| #697 | MERGED | Sleep Phase 4: native parity probes and prospective reference validation | Already on `main` |
| #698 | MERGED | Align Gen5 research envelope size bound with native parser | Already on `main` |
| #699 | OPEN (draft) | Protect off-wrist history admission and verify durable checkpoint rollback | Kept untouched; NOT duplicated |
| #516 | MERGED | Sleep numerical safeguards, reference gaps, native validation | Already on `main` |
| #533 | MERGED | Deterministic Chaos and Fault-Injection Lab | Already on `main` |
| #493 / #525 / #575 | OPEN (draft) | Incremental 72h hydration / sensor window consumers / R22 experiment | Untouched |

## 2. External Reference Repos & License Hygiene

| Repository | Default Branch | Pushed (UTC) | License | Key Extract / Provenance |
| --- | --- | --- | --- | --- |
| `DX23876/noop_forge` | `main` | 2026-12-23 | NOASSERTION | v13.1.1-dx handshake starvation fix after 3 failures, charging-time DB reclamation, read-back verified backups, PRs #156/#157/#158 |
| `ryanbr/noop` | `main` | 2026-10-25 | NOASSERTION | Reference v12.0/v12.1 baseline; superseded by `noop_forge` for active fixes |
| `DarioDML/OpenHoop` | `master` | 2026-12-23 | NOASSERTION | `docs/provenance.md` & `bandEvents.ts` (MG fw 50.43.2.0 console-matched events 61, 62, 63, 110, 112, 117, 120; opaque 124; HELLO rev 3) |
| `LeonardSEO/wearable5.0` | `main` | 2026-12-23 | **MITNC-1.0** (changed 2026-12-20) | Protocol facts only; no code copied |
| `eugenehp/whoop-rs` | `main` | 2026-12-22 | Apache-2.0 | Independent Rust BLE framing cross-check |
| `OpenStrap/protocol` | `main` | 2026-12-22 | **AGPL-3.0** | Protocol facts only; no code copied |
| `OpenStrap/edge` | `main` | 2026-12-22 | **AGPL-3.0** | Independent feature/lifecycle reference; no code copied |
| `b-nnett/goose` | `main` | 2026-06-02 | NONE | Historical reference only |
| `majcheradam/whoop-formulas` | `main` | 2026-12-17 | MIT | Score formula comparison reference (unverified clinically; not promoted) |

**Firmware 50.44.1.0 Note**: Public web search confirms WHOOP 50.44.1.0 release notes describe minor bug fixes/stability improvements; community reports indicate 50.43.x–50.44.x maintain stricter signed-token device lock behavior. No unverified bypasses attempted.

## 3. Finding Classification Matrix

| Area | Classification | Evidence & Action |
| --- | --- | --- |
| P0 BLE handshake starvation after 3 failures | **CONFIRMED DEFECT** | Fixed in PR #700 (`fix/ble-handshake-recovery-starvation`): unified cooldown checks across `autoConnectIfNeeded`, `BackgroundSyncScheduler`, `willRestoreState`, and `.poweredOn`; stopped burning cooldown when BT off; handled connected-unauthenticated links; cleared pause in `forgetPreferredBand()`. |
| P0 Truthful live-HR-only diagnostic | **CONFIRMED DEFECT / PARTIAL** | Added `BandDeviceHealthDiagnostic.liveHeartRateOnly` in PR #700. |
| P0 History sync & zero-data-loss (mixed R26/R18, relaunch, off-wrist) | **ALREADY IMPLEMENTED / IN FLIGHT** | Covered on `main` + PR #693 (mixed R26/R18 + relaunch) + PR #699 (off-wrist admission probe + late checkpoint XCTest). Zero duplication. |
| P0 Historical `bgSyncRegister rejected` in older Dec 11/14 logs | **ALREADY IMPLEMENTED** | `ios/project.yml` already configures `BGTaskSchedulerPermittedIdentifiers: [com.ribhupanwar.strap.history-sync]`. Older logs predate or were sideloaded without that plist entry. |
| P1 Event 63 signed fuel-gauge current (Python) | **CONFIRMED DEFECT** | `whoop/packets.py` unpacked Event 63 as `<5H` (unsigned), corrupting negative discharge currents. Fixed in `feat/firmware-event-diagnostics-20261223` while preserving backwards-compatible `extended_battery_words`. Ambient/cell label provenance kept neutral (`temp_a_c` / `temp_b_c`). |
| P1 Events 61, 62, 110, 112, 117, 120 decoders (Python + Swift) | **MISSING** | Implemented diagnostic-only decoders matching OpenHoop MG 50.43.2.0 console-verified layouts (`feat/firmware-event-diagnostics-20261223`). Zero mutation to wear state or sleep scoring. |
| P1 Event 124 (`RAW_SESSION_STATE`) | **CONFIRMED ON LOCAL HW (OPAQUE)** | Verified 18 frames (`body_len=12`, sample `01010103d90200000000003f`) in local `capture_arm_20261202_174536.jsonl`. Payload intentionally kept opaque. |
| P1 `GET_HELLO` rev 3 lock/certificate fields | **MISSING** | Implemented `lockFlags` (`0x40`/`0x80`) & `certCounterSeconds` (`u32@107`) in Python + Swift while keeping `body[0] == 2` rejected and `isMaverick` rev-1 invariant intact. |
| P1 Independent framing/CRC/decoder fuzzing | **IMPLEMENTED** | Added deterministic seeded 1,000-case malformed-frame fuzz + 100 single-bit corruption rejection checks in `tests/test_firmware_event_diagnostics.py`. |
| P1 SQLite storage profiling & idle/charging maintenance | **PARTIAL → IMPLEMENTED** | Real read-only snapshot profile (`history.sqlite`): **1,817.8 MB**, `443,798` pages (`4096 B`), **`freelist_count = 0` (0.00 MB reclaimable)**, `auto_vacuum = 0`. Added read-only `storageMetrics()` and guarded `performIdleMaintenance(...)` (passive WAL checkpoint only when idle & above threshold; never runs during active sync; never full `VACUUM`; bounded `incremental_vacuum` only if `auto_vacuum == INCREMENTAL`). |
| P1 Backup read-back verification, SHA-256 & atomic publish | **ALREADY IMPLEMENTED** | `ChunkedBackupRepository.swift` (content-addressed SHA-256 chunks, `.partial` + rename + `fsync`, sealed v2 manifests), `DailyLocalBackup.swift` (post-publication `verify(id)`), `StrapBackup.swift` (SHA-256 + atomic restore journal). |
| P2 Sleep intelligence (PRs #694–#697, #516) | **ALREADY IMPLEMENTED** | Resumed state preserved; no held-out night tuning; Dec 22 onset/07:16-vs-07:26 investigation remains shadow-only without arbitrary offsets. |
| P2 Physiological sensor intelligence | **PRESERVED / PROTECTED** | No protected production algorithms changed; all algorithm regression guards respected. |
| P2 TITAN activity & gym intelligence (#676, #678, #679, #688–#690) | **ALREADY IMPLEMENTED** | Existing datasets (`DSADS`, `REALDISP`, `MHEALTH`, `RecoFit`, `MM-Fit`, `uLift`) retained locally under `C:\STRAP-MCP\datasets`. |
| P2 HealthKit bridge | **ALREADY IMPLEMENTED** | `HealthKitBridge.swift` already uses deterministic external UUID deduplication, serialized export queue, and source ownership predicates. No duplicate bridge created. |
| P3 App stability & UI redesign | **NOT APPLICABLE / PRESERVED** | Existing UX preserved; no speculative redesign. |

## 4. Physical Validation Plan (Owner Device Required)

The following require owner-authorized physical WHOOP 5.0 / MG hardware and cannot be simulated on Windows:

1. **Handshake recovery after 3 failures**: induce 3 consecutive handshake timeouts, verify pause persists, wait 600s, verify single bounded probe recovers automatically in foreground, background (`BGProcessingTask`), or CoreBluetooth restoration without manual pairing.
2. **Connected live-HR-only state**: verify UI/diagnostics report `Connected (live HR only)` when 0x180D HR flows before `CLIENT_HELLO` confirmation.
3. **100 connect/disconnect cycles**: confirm zero stale-callback crashes, zero duplicate CCCD subscriptions, and bounded reconnect backoff.
4. **Extended offline backlog (1,000+ pages)**: verify WAL durability, zero premature ACK/trim, and exact replay after process kill before ACK.
5. **Wrist-off / wrist-on & charging transitions**: verify Event 120 / 110 / 117 diagnostic capture matches console telemetry without mutating wear state prematurely.
6. **Idle SQLite maintenance**: inspect `storageMetrics()` before/after charging pass; confirm zero raw row loss and non-blocking operation.

## 5. Rollback Instructions

Each change is isolated in its own branch/PR anchored on `9e40bf1c547787354ea2615dd4f0816fdcf59e73`:
- Revert PR #700 (`fix/ble-handshake-recovery-starvation`) to restore previous pause checks.
- Revert PR 2 (`feat/firmware-event-diagnostics-20261223`) to restore previous event/HELLO decoders.
- Revert PR 3 (`feat/sqlite-storage-hygiene-20261223`) to remove `storageMetrics()` / `performIdleMaintenance(...)` helpers.
