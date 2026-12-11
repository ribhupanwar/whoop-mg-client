# WHOOP 5.83.0 Complete A-to-Z BLE Behavioral Parity Matrix

**Primary Reference:** Decrypted WHOOP `5.83.0` IPA (`CFBundleVersion = 805928`, `AArch64` `Whoop` Mach-O) + physical WHOOP 5.0/MG captures (`dec05_history_peek.jsonl`, `whoop5_*.jsonl`) + STRAP `origin/main` (preserving PRs `#52`, `#157`, `#530`, `#538`, `#559`, and coordinating without conflict with active PR `#567`).

**WHOOP 4-Only Protocols (`NOT USABLE FOR WHOOP 5.0/MG`):**
- `0x02` (`GET_MAX_PROTOCOL_VERSION`), `0x07` (`REPORT_VERSION_INFO`), `0x23` (`GET_HELLO_HARVARD`), `RawDataPacketRev10`, `RawDataPacketRev11` — Gen4-only; Gen5 firmware silently no-ops or rejects.

---

## Step 2 — A-to-Z Coverage Matrix

| ID | Lifecycle Component | WHOOP 5.83.0 Binary Evidence & Sequence | STRAP Implementation & Parity Status |
|---|---|---|---|
| **A** | Bluetooth authorization & init | `WHPBLEManager.initCBCentralManager` (`0x1004b3f80..0x1004b4288`): `CBCentralManager(delegate:queue:options:)` with `CBCentralManagerOptionRestoreIdentifierKey` (`[0x10bacf0e0]` at `0x1004b412c`). | **Already implemented** (`BandLink.init(restoreIdentifier: "com.strap.band.central.v1")`). *Verified from binary.* |
| **B** | Central manager configuration | `WhoopCentralManagerDelegate` gates GATT operations on `cbManagerState == .poweredOn`; tracks `centralDomainState`. | **Already implemented** (`BandLink.centralManagerDidUpdateState`, `BandConnectionStateContract`). *Verified from binary.* |
| **C** | Device discovery & advertisement filters | Service-UUID scan (`FD4B0001-...`) + `CBPeripheral` name/RSSI matching (`WhoopPairingFeature`). | **Already implemented** (`BandDiscovery`, `BandLink.scanForBand`). *Verified from binary & capture.* |
| **D** | Device identity & FW identification | `0x2A24..0x2A29` (DIS) + `CLIENT_HELLO (0x91)` 104B rev-1 payload (`opticalDiscriminator < 38` MG vs `48..<86` 5.0, serial, FW/sigproc versions). | **Already implemented** (`Gen5HelloInfo.decodeFromCommandResponse` in `BandCommandResult.swift`). *Verified from binary & physical capture.* |
| **E** | Pairing & legitimate authentication | Just-Works pairing triggered on `CLIENT_HELLO (0x91)` write-with-response + `StrapUnlockService` (`0x1064d78c0`, non-blocking if unlocked). | **Already implemented** (`BandLink.maybeBeginHandshake(bondProbe:)`, `confirmHelloIfReady`). *Verified from binary & capture.* |
| **F** | Saved device association | Persists `preferredBandID`; never wipes paired UUID on transient disconnect; only surfaces reset on confirmed lost bond (`0x10049e8a4`). | **Already implemented** (`BandLink.preferredBandID`, `bondRecoveryPausedAt`). *Verified from binary.* |
| **G** | GATT service discovery | `discoverServices([FD4B, 180D, 180A, 180F])` only after `.poweredOn` + `didConnect`. | **Already implemented** (`BandLink.centralManager(_:didConnect:)`). *Verified from binary.* |
| **H** | Characteristic discovery | Tracks `commandTo` (`fd4b0002`), `commandFrom` (`fd4b0003`), `events` (`fd4b0004`), `data` (`fd4b0005`), `memfault` (`fd4b0007`), `0x2A37`, `0x2A19` (`0x107093348..0x107093450`). | **Already implemented** (`BandDiscoveryGate` in `BandConnectionCoordinator.swift`). *Verified from binary.* |
| **I** | Notification subscription sequence | `subscribedToAllEssentialCharacteristics` (`0x10ab2c910`) gates `HELLO` confirmation until `setNotifyValue(true)` callbacks complete. | **Already implemented** (`BandDiscoveryGate.isSubscriptionReadyForHelloConfirmation`). *Verified from binary.* |
| **J** | `CLIENT_HELLO` handshake | `HelloRetryService` (`0x101b62be4`) sends `0x91 [0x01]`, extracts serial/FW/battery/wrist/clock (`tsSeconds`). | **Already implemented** (`BandLink.maybeBeginHandshake`, `HelloExchange`). *Verified from binary & physical capture.* |
| **K** | Command construction & sequence tracking | `23 <seq> <opcode> <body...>` framed with CRC-16 + CRC-32 (`Gen5Frame.build`); origin sequence matched on `0x24` response. | **Already implemented** (`BandLink.enqueue`, `BandCommandResult`). *Verified from binary & physical capture.* |
| **L** | ATT write scheduling & responses | `WhoopDeviceSynchronousServiceExecutor` (`0x1017cce50..0x1017d2e14`) serializes writes across 4 priority lanes (`low`, `normal`, `high`, `immediate`). | **Already implemented** (`BandCommandPriority`, `BandCommandQueueScheduler`). *Verified from binary.* |
| **M** | History range, clock & cursor management | `DeviceConnectionStage` (`0x10acf3220`) runs `validatingClock -> updatingClock -> retrievingUpdatedClock` (`GET_CLOCK` `0x0B` / `0x93`) + `GET_DATA_RANGE` (`0x22`). | **Newly implemented**: Added `BandCommand.getClock (0x0B)` / `getClockGen5 (0x93)`, `Gen5ClockResponse` decoder, and `BandLink.refreshClock()` on readiness (`confirmHelloIfReady`). *Verified from binary & `dec05_history_peek.jsonl`.* |
| **N** | Historical transfer initiation | `HistoricalPullDeviceService` (`0x1017e1800..0x1017ea600`) single-flight guard + `StartHistoricalPull` (`0x16`) after `GET_DATA_RANGE` (`0x22`) + readiness. | **Already implemented** (PR `#559` + active PR `#567` staging `0x22` before `0x16`). *Verified from binary & capture.* |
| **O** | Notification reassembly & CRC validation | `PacketStitcher` (`0x10182b500..0x10182d150`) enforces header CRC-16, payload CRC-32, and bounded loop guard (`MaximumStitchingLoopsReached`). | **Already implemented** (`Gen5Frame` bounded `scanStepLimitHits`). *Verified from binary.* |
| **P** | Historical burst accounting | `HistoricalPullValidator` (`0x1018081d4..0x101808218`): tracks missing & extra frames per `HISTORY_END` (`0x31/0x02`) token, up to **15** retries (`cmp x9, #0xf`). | **Newly implemented**: Raised `HistoryTransferIntegrityTracker.maxGapRetries` default from `3` to `15` (strictly keeping 0-missing ACK gating). *Verified from binary.* |
| **Q** | Durable persistence & safe trim ACK | `StrapHistoricalDataStore.storeHistoricalData` (`0x101c55b34`) commits SQLite transaction **before** sending `0x17` (`SendHistoricalBurstResult`). | **Already implemented** (`BandLink.persistHistoryChunk` commits SQLite before `enqueue(0x17)`). *Verified from binary.* |
| **R** | Transfer completion & next-burst scheduling | `HISTORY_COMPLETE` (`0x31/0x03`) + `didCompleteHistoricalPull` (`0x101b7f270`) + incremental drain until empty burst. | **Already implemented** (`BandLink.finishCompletedDrainIfReady`). *Verified from binary.* |
| **S** | Realtime HR & concurrent sensor streams | Type `0x28` (`REALTIME_HR` `0x03`), `0x180D/0x2A37`, Type `0x2B` IMU (`0x51` + `0x6A [1,1]`), R17 passive ECG. | **Already implemented** (`BandLink.syncSensorStreamPlan`, `LiveSensorLeaseRegistry`). *Verified from capture.* |
| **T** | Background & foreground lifecycle | `WHPBLEHistoricalDataManager` (`0x1004aa434..0x1004aa7f0`) guards `backgroundTimeRemaining <= 170.0s` (`0x1004aa620`), cancels foreground timer on background, sends `0x14` abort. | **Already implemented** (`BackgroundSyncScheduler` expiration hook + `abortHistoricalTransmits 0x14`). *Verified from binary.* |
| **U** | Connection restoration after termination | `willRestoreState` (`0x1004b9ba8`, `0x1064e8290`) records restored peripheral and defers `discoverServices` until `.poweredOn`. | **Already implemented** (`BandRestoredStateCoordinator` + `deferUntilPoweredOn`). *Verified from binary.* |
| **V** | Automatic reconnect & backoff | `ios-reconnection-throttle` (`0x10012ff74`, `0x100130b30`) prevents rapid reconnect storms. | **Already implemented** (`ReconnectBackoffPolicy`). *Verified from binary.* |
| **W** | Silent-transfer recovery | Non-trimming `0x14` abort + link rebuild (`GATT/CCCD/HELLO`) on accepted-but-silent `0x16`. | **Handled in active PR `#567`** (untouched here to avoid conflict). |
| **X** | Battery, thermal & memory management | Bounded `HistoryDrainBuffer` eviction via `ContiguousDurablePrefixTracker` (`<= 512` records/batch), `0x1A` / `0x30/0x03` / `0x30/0x3F` battery telemetry. | **Already implemented** (`HistoryTransferEngine.ContiguousDurablePrefixTracker`). *Verified from binary.* |
| **Y** | Firmware-specific compatibility & errors | Handles `flashNotReady` (`0x10ab10d63`), `0x24` `PENDING` (`2`) / `UNSUPPORTED` (`3`), Gen4-only opcodes excluded on Gen5. | **Already implemented + newly documented** (`BandUUIDs` Gen4-only exclusions). *Verified from binary & capture.* |
| **Z** | End-to-end integrity & metric refresh | `HistoryDatabase` atomic SQLite commit -> `PhysiologicalFeatureProvider` -> `SleepReport` / `Recovery` / `HealthMonitor` refresh. | **Already implemented** (`BandLink.persistHistoryChunk` -> `recalculateRetainedMetrics`). *Verified from binary.* |

---

## Step 3 — Root-Cause Analysis of Recurring Sync Failures

1. **53 Missing Packets / 7 Missing Packets:**
   - **Binary finding (`0x1018081d4..0x101808218`):** WHOOP `5.83.0` `HistoricalPullValidator` allows up to **15** burst retry attempts (`cmp x9, #0xf`) and, after attempt 6, tolerates up to 2 missing packets (`csel x10, xzr, x10, lt`) before advancing past a damaged flash page at attempt 15.
   - **STRAP cause:** `HistoryTransferIntegrityTracker` previously defaulted to `maxGapRetries = 3`, exhausting retries too early on transient RF burst drops (`7` or `53` missing packets). Raising `maxGapRetries` to `15` (while keeping STRAP's strict 0-missing ACK gate) gives transient drops full 15-attempt recovery without silent data loss.
2. **Morning History Transfer Failure:**
   - **Binary finding (`0x10acf3220`):** WHOOP `5.83.0` validates device RTC (`GET_CLOCK` `0x0B` / `SET_CLOCK` `0x0A`) during connection readiness before `HistoricalPullService`, and guards `backgroundTimeRemaining <= 170.0s`.
   - **STRAP cause:** STRAP never issued `GET_CLOCK (0x0B)` on readiness (only passively observing `HISTORY_END` timestamps after drain start). Adding read-only `GET_CLOCK (0x0B)` on readiness (`confirmHelloIfReady`) validates RTC drift before history offload.
3. **Firmware Accepts History Request (`0x16` ACK) But Sends No Records:**
   - **Active PR `#567`** addresses `GET_DATA_RANGE (0x22)` staging before `0x16` and link-rebuilding silent-offload recovery (CCCD/GATT/HELLO rebuild on a fresh session). Hardware trace validation on a physical WHOOP 5.0/MG remains required to confirm firmware-side producer behavior.
