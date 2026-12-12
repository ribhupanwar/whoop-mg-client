# WHOOP 5.83.0 BLE Protocol & Client Pipeline Gap Analysis

**Date:** 2026-12-12  
**Baseline Branch:** `feat/whoop-583-ble-az-parity` (HEAD `7de69e18`, building on merged PRs `#567`, `#568`, `#590`, and prior BLE forensics in [`docs/WHOOP_5830_BLE_AZ_PARITY_MATRIX.md`](../WHOOP_5830_BLE_AZ_PARITY_MATRIX.md))  
**Primary Binary:** Decrypted WHOOP `5.83.0` IPA (`CFBundleVersion = 805928`, `AArch64` Mach-O, 218,610,240 bytes)  
**Cross-References:** Ghidra 12.2 (`WHOOP_5.83.0.rep`, 210,741 functions), retained physical captures (`dec05_history_peek.jsonl`, `whoop5_*.jsonl`), and public references (`NOOP`, `OpenStrap`, `TROOP`, `wearable5.0`, `whoop5-protocol`, `whoop-ble-swift`, `whoop-rs`).

---

## 1. Evidence Classification Discipline

- **Observed fact:** Directly observed in physical WHOOP 5.0/MG captures or runtime logs.
- **Static inference:** Deduced from WHOOP `5.83.0` ARM64 Mach-O strings/metadata/disassembly without a live physical trace of that specific branch.
- **Unverified / Unresolved:** Public repository claim or hardware-side behavior not yet proven on physical WHOOP 5.0/MG hardware.
- **Unsafe to reproduce:** Destructive commands, speculative writes, or vendor tolerances that weaken raw-before-ACK durability.

---

## 2. Phase 1 & Phase 2 — Complete BLE & Client Pipeline Matrix

| Area | WHOOP `5.83.0` Behavior (IPA / Capture) | STRAP Status | Classification | Notes / Gap Details |
|---|---|---|---|---|
| **1. Service & Characteristic Discovery** | Discovers `FD4B0001` (`0002..0005, 0007`), `180D` (`2A37`), `180A` (`2A24..2A29`), `180F` (`2A19`). Also contains `8A580001` and `61080001` UUID families (`0x9e6ca70..0x9e6cdd0`). | `BandUUIDs.swift`, `BandLink.swift:8974-9007` | **Already implemented** (`FD4B`, `180D`, `180A`, `180F`) / **Unsupported** (`6108`, `8A58` dev/alternate UUIDs) | `FD4B` + standard SIG services are discovered and tracked via `BandDiscoverySubscriptionGate`. `6108`/`8A58` are not used on production Gen5/MG bands. |
| **2. Connection Handshake & Init Sequence** | `subscribedToAllEssentialCharacteristics` -> `HelloRetryService` (`0x91 [0x01]`) -> `StrapUnlockService` (non-blocking if unlocked) -> `ClockService` (`0x0B`) -> ready. | `BandLink.swift` (`maybeBeginHandshake`, `confirmHelloIfReady`, `clockPreflight`) | **Already implemented** | Strict sequence: CCCD subscribe -> `0x91` -> `0x0B` clock preflight -> `0x22` range -> `0x16` history. |
| **3. Notification Subscription Order** | Subscribes to `fd4b0003`, `fd4b0004`, `fd4b0005`, `fd4b0007` (`memfault`), `2A37`, `2A19`; handles `Insufficient Authentication` by triggering Just-Works bond via `0x91`. Restored sessions re-arm stale CCCDs. | `BandLink.swift:9064-9164`, `RestoredCCCDRearmTracker` (`7de69e18`) | **Already implemented** | Commit `7de69e18` added off->on CCCD re-arm on `willRestoreState` sessions. |
| **4. Auto-Reconnect & State Restoration** | `CBCentralManagerOptionRestoreIdentifierKey`, `willRestoreState` defers GATT until `.poweredOn`, 3-tier `retrieveConnectedPeripherals` -> `retrievePeripherals` -> filtered scan, `ios-reconnection-throttle` against rapid disconnect storms, preserves `preferredBandID` unless bond lost. | `BandRestoredStateCoordinator`, `BandLink.swift:4470-4536, 8593-8962`, `ReconnectBackoffPolicy.swift` | **Partially implemented** | `ReconnectBackoffPolicy.reconnectDelay` throttles unauthenticated fast failures (`30s`), **but returns `0s` for `wasAuthenticated && fastFailure`**, allowing tight reconnect storms on unstable authenticated links. |
| **5. Historical & Live Sensor Acquisition** | Single-flight `0x22` -> `0x16`, `0x28` Type-40 HR/RR, `0x2A37` SIG HR, `0x51` + `0x6A [1,1]` IMU, passive R17 ECG. | `BandLink.swift`, `LiveSensorLeaseRegistry`, `HistoryTransferEngine.swift` | **Already implemented** | Startup producer deferral (`818aca27`) prevents control traffic from starving bounded history startup. |
| **6. Background Synchronization** | `WHPBLEHistoricalDataManager` + `backgroundTimeRemaining` guard + `BGProcessingTask` + `0x14` abort before OS suspension; `tooManyPacketsReceivedInBackground` / bounded background drain. | `BackgroundSyncScheduler.swift`, `BandLink.swift:1908-1991, 4759-4833` | **Partially implemented** | `BGProcessingTask` expiration sends `0x14` + `finishDrain`, **but** `readHistory()`, `tickDrain()`, and `handleApplicationDidEnterBackground()` do not check `UIApplication.backgroundTimeRemaining` or send `0x14` when backgrounded/woken outside `BGProcessingTask`. |
| **7. Transfer Completion & ACK** | `0x31/0x02` (`HISTORY_END` with 8-byte token) -> SQLite durable commit -> `0x17` (`HISTORICAL_DATA_RESULT`) -> `0x31/0x03` (`HISTORY_COMPLETE`). Vendor retries up to 15x and tolerates `<= 2` missing after attempt 6. | `BandLink.swift:7471-7547`, `HistoryTransferEngine.swift` | **Already implemented** (with **Deliberate safety difference**) | STRAP enforces strict zero-missing ACK gating and bounded 2-attempt outer repair (`43330ac0` completes non-trimming `0x14` abort before terminal disconnect). Vendor missing-packet tolerance is **Unsafe to reproduce**. |
| **8. Packet Routing & Fragmentation** | `PacketStitcher` reassembles fragmented frames (`0x24`, `0x26`, `0x28`, `0x2B`, `0x2F`, `0x30`, `0x31`, `0x32`, `0x33`, `0x34`, `0x36`), `memfault` (`fd4b0007`) passthrough. | `Gen5Frame.swift`, `BandLink.swift:7065-7580` | **Already implemented** | Bounded `scanStepLimitHits`, CRC-16 + CRC-32 validation, `memfault` routed to diagnostic counter without biometric parsing. |
| **9. Timeout, Retry & Error Recovery** | `WhoopDeviceSynchronousServiceExecutor` 4 priority lanes, `0x24` `PENDING` (`0x02`) / `UNSUPPORTED` (`0x03`), `flashNotReady`, `0x14` abort recovery. | `BandCommandQueueScheduler`, `BandLink.swift:5703-5735, 7548-7582` | **Already implemented** | Priority lanes with starvation protection, `PENDING` (`0x02`) non-consuming handling, bounded `0x14` abort before disconnect. |
| **10. Sensor Config & Capability Negotiation** | `CLIENT_HELLO` (`0x91`) `opticalDiscriminator` (`< 38` MG vs `48..<86` 5.0), `FirmwareFeatureFlags`, `RemoteDeviceConfigSync`, `StrapUnlockService`. | `Gen5HelloInfo`, `BandLink.swift` | **Already implemented** (`CLIENT_HELLO` hardware ID) / **Unsupported** (`FirmwareFeatureFlags` / `RemoteDeviceConfigSync` cloud-backed endpoints) | STRAP is cloud-independent; cloud-pushed feature flags and remote config sync are out of scope. |
| **11. Firmware Compatibility** | Excludes Gen4-only opcodes (`0x02`, `0x07`, `0x23`), reacts to `0x30` hardware events (`boot 0x0F`, `flashInitComplete 0x1C`, `strapConditionReport 0x1D`, `rtcLost 0x0D`, `setRTC 0x10`). | `BandUUIDs.swift`, `BandHardwareEventDecoder.swift`, `BandLink.swift:8445-8511` | **Partially implemented** | `BandLink.handleHardwareEventPacket` handles `0x07..0x0A, 0x0D, 0x0E, 0x10, 0x12, 0x15, 0x16, 0x18, 0x1F, 0x21, 0x22, 0x7C` and `WhoopStatusPacket` (`0x03`, `0x1D`), **but ignores `boot (0x0F)` and `flashInitComplete (0x1C)`**. |
| **12. Client Processing & Cloud Boundaries** | `StrapHistoricalDataStore` commits SQLite before `0x17`, tracks watermarks, and uploads to cloud. | `HistoryDatabase.swift`, `HistoricalArchiveWriter.swift`, `BandLink.swift` | **Already implemented** (local-first) | STRAP preserves raw-before-ACK and runs all physiological processing locally on-device. |

---

## 3. Phase 4 — Public Reference Cross-Check

- **NOOP (`ryanbr/noop`):** Confirms `FD4B` UUID family, `0x91` `CLIENT_HELLO`, `0x22` `GET_DATA_RANGE`, `0x16` `SEND_HISTORICAL_DATA`, `0x17` 8-byte token ACK, and off->on CCCD re-arm on restored sessions (already verified in `7de69e18`).
- **OpenStrap / OpenStrap Edge / TROOP:** Confirms exponential reconnect backoff `[1, 2, 4, 8, 16, 30]s`, `0x28` realtime HR, `0x30` hardware events, and local-only SQLite persistence.
- **wearable5.0 / whoop5-protocol / whoop-ble-swift / whoop-rs:** Community implementations vary between Gen4 (`0x02`, `0x07`, `0x23`) and Gen5 (`0x91`, `0x0B`, `0x22`, `0x16`, `0x17`, `0x51`/`0x6A`). Cross-check against WHOOP `5.83.0` Mach-O and retained `dec05_history_peek.jsonl` / `whoop5_*.jsonl` confirms Gen4 opcodes are non-functional on WHOOP 5.0/MG and `0x0B` (not `0x93`) is the observed Gen5 `GET_CLOCK` opcode on physical captures.

---

## 4. Phase 3 — Targeted Improvements Implemented

1. **Background Execution Budget Guard (`BackgroundHistoryBudgetPolicy`):**
   - Prevents starting a doomed history drain in the background without a `BGProcessingTask` when `backgroundTimeRemaining < 15s`.
   - Aborts an active non-`BGProcessingTask` drain cleanly with `ABORT_HISTORICAL_TRANSMITS (0x14)` when `backgroundTimeRemaining <= 5s` when the actual remaining budget is low; an ordinary foreground-to-background transition does not terminate an otherwise valid drain.
2. **Hardware Event Lifecycle Reactions (`boot 0x0F`, `flashInitComplete 0x1C`):**
   - `boot (0x0F)`: Resets volatile `imuProducerActive` state and records `hardware_boot` diagnostic.
   - `flashInitComplete (0x1C)`: Records `flash_init_complete` diagnostic and triggers `refreshAutomaticHistoryIfDue()` if history recovery/incomplete sync is pending on a ready link.
3. **Authenticated Rapid-Disconnect Storm Throttle (`ReconnectBackoffPolicy`):**
   - Applies bounded exponential backoff (`[1, 2, 4, 8, 16, 30]s`) when `wasAuthenticated && fastFailure` (rapidly dropping authenticated link) instead of returning `0s` and storming CoreBluetooth.

## Conflict reconciliation against main 6a120a2d

- Preserve main's serialized initial vendor notification registration. Restored cached subscriptions are cycled OFF then ON in the existing planner slot; the OFF callback never settles that slot. Fresh connections keep their normal registration sequence. No parallel CCCD writes introduced.
- Apply the budget guard at the common drain entry and active-drain tick only. Removed the accidental abort blocks from unrelated memory, research, analysis and drain setup paths. Low budget uses the existing correlated non-trimming recovery instead of immediately closing the capture. It cannot guarantee iOS grants enough time to receive an abort response.
- Reconnect policy and observed boot/flash-init diagnostics are covered by targeted tests. All modifications are unverified on physical devices until native CI and controlled device validation pass. No physiological algorithm or firmware writes changed.
