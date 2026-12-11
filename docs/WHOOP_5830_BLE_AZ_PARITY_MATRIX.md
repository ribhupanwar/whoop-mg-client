# WHOOP 5.83.0 Complete A-to-Z BLE Behavioral Parity Matrix

**Primary Reference:** Decrypted WHOOP `5.83.0` IPA (`CFBundleVersion = 805928`, `AArch64` `Whoop` Mach-O) + physical WHOOP 5.0/MG captures (`dec05_history_peek.jsonl`, `whoop5_*.jsonl`) + STRAP `origin/main` (preserving PRs `#52`, `#157`, `#530`, `#538`, `#559`, and coordinating without conflict with active PR `#567`).

**Evidence Classification:**
- **Observed fact:** Directly observed in physical WHOOP 5.0/MG BLE captures or runtime logs.
- **Static inference:** Deduced from WHOOP `5.83.0` ARM64 disassembly, `__swift5_fieldmd`, or `__cstring` (not directly observed in a physical trace unless also marked Observed).
- **Unresolved hardware behavior:** Firmware-side state or missing physical trace that cannot be proven from the iOS binary alone.

**WHOOP 4-Only Protocols (`NOT USABLE FOR WHOOP 5.0/MG`) & Research Candidates:**
- `0x02` (`GET_MAX_PROTOCOL_VERSION`), `0x07` (`REPORT_VERSION_INFO`), `0x23` (`GET_HELLO_HARVARD`) — Gen4-only; silently no-op or unsupported on Gen5.
- `RawDataPacketRev10` (`0x98e0ed0`) and `RawDataPacketRev11` (`0x98e1430`) — preserved as **diagnostic research candidates only**; legacy Gen4 offsets are **NOT** treated as verified Gen5 layouts.

---

## Step 2 — A-to-Z Coverage Matrix

| ID | Lifecycle Component | Evidence & Binary / Capture Reference | STRAP Implementation & Status |
|---|---|---|---|
| **A** | Bluetooth authorization & init | *Static inference:* `WHPBLEManager.initCBCentralManager` (`0x1004b3f80..0x1004b4288`) passes `CBCentralManagerOptionRestoreIdentifierKey`. | **Already implemented** (`BandLink.init(restoreIdentifier: "com.strap.band.central.v1")`). |
| **B** | Central manager configuration | *Static inference:* `WhoopCentralManagerDelegate` gates GATT calls on `cbManagerState == .poweredOn`. | **Already implemented** (`BandLink.centralManagerDidUpdateState`, `BandConnectionStateContract`). |
| **C** | Device discovery & advertisement filters | *Observed fact + Static inference:* Service-UUID scan (`FD4B0001-...`) + `CBPeripheral` matching. | **Already implemented** (`BandDiscovery`, `BandLink.scanForBand`). |
| **D** | Device identity & FW identification | *Observed fact + Static inference:* `0x2A24..0x2A29` + `CLIENT_HELLO (0x91)` 104B rev-1 (`opticalDiscriminator < 38` MG vs `48..<86` 5.0). | **Already implemented** (`Gen5HelloInfo.decodeFromCommandResponse`). |
| **E** | Pairing & legitimate authentication | *Observed fact + Static inference:* Just-Works pairing on `0x91` write-with-response; `StrapUnlockService` (`0x1064d78c0`, non-blocking if unlocked). | **Already implemented** (`BandLink.maybeBeginHandshake(bondProbe:)`, `confirmHelloIfReady`). |
| **F** | Saved device association | *Static inference:* Persists `preferredBandID`; clears only on explicit unpair or confirmed lost bond (`0x10049e8a4`). | **Already implemented** (`BandLink.preferredBandID`, `bondRecoveryPausedAt`). |
| **G** | GATT service discovery | *Static inference:* `discoverServices([FD4B, 180D, 180A, 180F])` only after `.poweredOn` + `didConnect`. | **Already implemented** (`BandLink.centralManager(_:didConnect:)`). |
| **H** | Characteristic discovery | *Static inference:* Tracks `commandTo` (`fd4b0002`), `commandFrom` (`fd4b0003`), `events` (`fd4b0004`), `data` (`fd4b0005`), `memfault` (`fd4b0007`), `0x2A37`, `0x2A19`. | **Already implemented** (`BandDiscoveryGate` in `BandConnectionCoordinator.swift`). |
| **I** | Notification subscription sequence | *Static inference:* `subscribedToAllEssentialCharacteristics` (`0x10ab2c910`) gates `HELLO` confirmation. | **Already implemented** (`BandDiscoveryGate.isSubscriptionReadyForHelloConfirmation`). |
| **J** | `CLIENT_HELLO` handshake | *Observed fact + Static inference:* `HelloRetryService` (`0x101b62be4`) sends `0x91 [0x01]`. | **Already implemented** (`BandLink.maybeBeginHandshake`, `HelloExchange`). |
| **K** | Command construction & sequence tracking | *Observed fact:* `23 <seq> <opcode> <body...>` with CRC-16 + CRC-32; matched via `originSequence` on `0x24`. | **Already implemented** (`BandLink.enqueue`, `BandCommandResult`). |
| **L** | ATT write scheduling & responses | *Static inference:* `WhoopDeviceSynchronousServiceExecutor` (`0x1017cce50..0x1017d2e14`) 4 priority lanes. | **Already implemented** (`BandCommandPriority`, `BandCommandQueueScheduler`). |
| **M** | History range, clock & cursor management | *Observed fact (`0x0B` in `dec05_history_peek.jsonl`) + Static inference (`DeviceConnectionStage @ 0x10acf3220`):* `GET_CLOCK` (`0x0B`, synthetic/public `0x93`) before `GET_DATA_RANGE` (`0x22`). | **Newly implemented:** Shared `startDraining` gate requires one bounded `GET_CLOCK (0x0B)` preflight per authenticated connection generation. Publish a clock observation only after both ATT completion and a matching final `commandFrom` response. Pending replies, duplicate replies, invalid payloads, unsupported responses and the timeout have distinct handling. Fallback preserves the existing history-clock policy; it does not establish clock synchronization. |
| **N** | Historical transfer initiation | *Observed fact + Static inference:* `HistoricalPullDeviceService` (`0x1017e1800..0x1017ea600`) single-flight + `0x22` -> `0x16`. | **Already implemented** (PR `#559` + active PR `#567`). |
| **O** | Notification reassembly & CRC validation | *Static inference:* `PacketStitcher` (`0x10182b500..0x10182d150`) bounded loop guard + CRC-16/CRC-32. | **Already implemented** (`Gen5Frame` bounded `scanStepLimitHits`). |
| **P** | Historical burst accounting | *Static inference:* `HistoricalPullValidator` (`0x1018081d4..0x101808218`) tracks missing/extra per `HISTORY_END` (`0x31/0x02`) up to 15 retries. | **Deliberate safety difference:** Retain `maxGapRetries = 3` within a pass and the existing two-repair outer budget. Reset token/ACK/corruption state for each fresh pass; carrying the entire tracker across passes can block a fully revalidated retransmission. Neither 15 physical retries nor the vendor's missing-packet tolerance is adopted. Strict zero-missing ACK gating remains. |
| **Q** | Durable persistence & safe trim ACK | *Static inference:* `StrapHistoricalDataStore` (`0x101c55b34`) commits SQLite **before** `0x17`. | **Already implemented** (`BandLink.persistHistoryChunk` commits SQLite before `enqueue(0x17)`). |
| **R** | Transfer completion & next-burst scheduling | *Static inference:* `HISTORY_COMPLETE` (`0x31/0x03`) + `didCompleteHistoricalPull` (`0x101b7f270`). | **Already implemented** (`BandLink.finishCompletedDrainIfReady`). |
| **S** | Realtime HR & concurrent sensor streams | *Observed fact:* Type `0x28` (`0x03`), `0x180D/0x2A37`, Type `0x2B` IMU (`0x51` + `0x6A [1,1]`), R17 passive ECG. | **Already implemented** (`BandLink.syncSensorStreamPlan`, `LiveSensorLeaseRegistry`). |
| **T** | Background & foreground lifecycle | *Static inference:* `WHPBLEHistoricalDataManager` (`0x1004aa434..0x1004aa7f0`) guards `backgroundTimeRemaining <= 170.0s` (`0x1004aa620`), sends `0x14` abort. | **Already implemented** (`BackgroundSyncScheduler` expiration hook + `0x14`). |
| **U** | Connection restoration after termination | *Static inference:* `willRestoreState` (`0x1004b9ba8`, `0x1064e8290`) defers `discoverServices` until `.poweredOn`. | **Already implemented** (`BandRestoredStateCoordinator` + `deferUntilPoweredOn`). |
| **V** | Automatic reconnect & backoff | *Static inference:* `ios-reconnection-throttle` (`0x10012ff74`, `0x100130b30`). | **Already implemented** (`ReconnectBackoffPolicy`). |
| **W** | Silent-transfer recovery | *Observed fact (on-device failure) + Static inference:* `0x14` abort + fresh GATT/CCCD/HELLO rebuild. | **Handled in active PR `#567`** (untouched here). |
| **X** | Battery, thermal & memory management | *Static inference:* Bounded `HistoryDrainBuffer` eviction (`<= 512`/batch), `0x1A` / `0x30/0x03` / `0x30/0x3F` battery telemetry. | **Already implemented** (`ContiguousDurablePrefixTracker`). |
| **Y** | Firmware-specific compatibility & errors | *Static inference:* `flashNotReady`, `0x24` `PENDING` (`2`) / `UNSUPPORTED` (`3`), Gen4-only exclusions. | **Already implemented + documented** (`BandUUIDs` Gen4-only exclusions). |
| **Z** | End-to-end integrity & metric refresh | *Static inference:* `HistoryDatabase` commit -> `PhysiologicalFeatureProvider` -> `SleepReport` / `Recovery`. | **Already implemented** (`BandLink.persistHistoryChunk` -> `recalculateRetainedMetrics`). |

---

## Step 3 — Recurring Sync Failure Analysis (Observed vs Static vs Unresolved)

1. **53 Missing Packets / 7 Missing Packets:**
   - *Static inference (`0x1018081d4..0x101808218`):* WHOOP `5.83.0` uses up to 15 burst retries and tolerates `<= 2` missing packets after attempt 6.
   - *STRAP production lifecycle:* `BandLink.recoverHistoryTransfer` enforces `historyRepairAttempts < 2` (2 bounded outer repairs before cooldown + disconnect, protecting thermal/battery/background budgets), and `startCaptureFile()` resets pass-scoped token state. Retain the existing outer repair budget and strict zero-missing ACK gating. The static retry constant is not proof of the cause of the 53/7-packet failures or that more attempts would recover them.
2. **Morning History Transfer Failure:**
   - *Static inference (`0x10acf3220`) + Observed fact (`dec05_history_peek.jsonl`):* `GET_CLOCK (0x0B)` is now requested by a shared history-entry gate before opening the drain. Only an actual write completion and a matching valid final response can publish a drift observation. The causal role of the RTC in the morning failure remains unproven.
3. **Firmware Accepts History Request (`0x16` ACK) But Sends No Records:**
   - *Unresolved hardware behavior:* Requires a live post-install WHOOP 5.0/MG BLE trace to establish firmware-side producer silence; handled in active PR `#567`.

## Independent integration correction (follow-up to 19a59a44)

- Removed the undefined transport lifecycle enum case; existing connection UI semantics remain unchanged. Use the actual command sequence (not a hard-coded zero) and the production frame handler in regression tests.
- Apply the clock gate to every history entry, including manual and automatic requests and a fresh link after recovery. The queue-time deadline removes an unsent clock command, never the in-flight ATT slot. A missing ATT completion remains subject to the existing transport timeout/reconnect path.
- Do not mutate clock/fallback state for an early-only response, a pending response, a duplicate, a malformed success, or a stale origin sequence. An anomalous drift observation is not a confirmed clock synchronization. No SET_CLOCK command added.
- Reverted cross-pass preservation of the entire integrity tracker: it mixes old token lifecycles and corruption counters with new transfer evidence. Keep the established outer repair budget and validate every new pass independently. No vendor 15-retry behavior is claimed.
- Tests exercise response-before-write, write-before-response, wrong route/opcode/sequence, unauthenticated response, pending status, invalid success, duplicate and late response after timeout. These are deterministic handler tests, not a physical end-to-end BLE validation. Native CI and the combined #567/#568 merge result must be checked before claiming release readiness.


## Integration with #567 — provisional responses
The December 11 diagnostic archive's retained November 17 capture contains a
CRC-valid commandFrom GET_DATA_RANGE reply with result 0x02 (PENDING), origin
sequence 0x04, followed by a matching result 0x01 (SUCCESS) with the range body.
The #567 one-shot range response gate previously consumed the provisional
reply and rejected the actual final result. The same issue existed for
history request/abort/ACK exchanges, which treated any non-success as final
rejection. This integration preserves #567's fresh-link recovery, range
preflight, backoff, zero-record/backlog and durability checks, and adds the
#568 clock gate on top of that implementation. PENDING leaves the final
response slot available and does not release the five-second no-response
fallback; the existing hard readiness deadline bounds a stuck pending query.
Tests exercise the actual range handler and matching/wrong-sequence pending
state. The retained capture proves the protocol distinction, not that this
is the sole cause of the owner's December 11 silent offload. Native CI and
a fresh physical trace remain required.
