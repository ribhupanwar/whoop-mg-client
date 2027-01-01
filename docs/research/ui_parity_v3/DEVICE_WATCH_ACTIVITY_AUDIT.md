# Device, Watch and activity presentation audit

Base: `b691b6aae15f76c8529c53ef4fc2ae1ae2729d79`. This lane changes presentation only. It does not change device commands, pairing, sync, recording, location processing, physiological calculations, persistence, entitlements or target membership.

## Implemented corrections

| File | Source-supported problem | Change |
| --- | --- | --- |
| `ios/Strap/GPSRunView.swift` | Prestart used raw `isConnected` to show READY while authentication could still be pending; disconnected state repeated HR WAITING. | Bind the existing `connectionPresentation.title`. A confirmed connection with no fresh HR says Waiting for live HR. Numeric HR retains its existing freshness gate. |
| `ios/Strap/GPSRunView.swift` | Live footer collapsed every connected transport into WHOOP CONNECTED; raw battery percentage did not show freshness. | Reuse `BandConnectionIndicator` and `BandBatteryPresentation`. Authentication, synchronization and reconnecting remain distinct; stale readings say “last”. Device model/name elsewhere is preserved. |
| `ios/Strap/GPSRunView.swift` | Picker and strain-ring animations ignored Reduce Motion. | Respect Reduce Motion and deterministic visual capture, using shared `StrapMotion` tokens. |
| `ios/Strap/DeviceSettingsView.swift` | Research snapshot converted the default charging Boolean into a known false reading before a charging observation; disconnected wrist state lacked an unavailable qualifier. | Share the same optional charging and connection presentation used by Device Settings. Distinguish Bluetooth link from confirmed connection, and current from last battery reading. |
| `ios/Strap/DeviceSettingsView.swift` | Test Vibration Buzz had a small text-sized plain button. | Apply the existing 44-point minimum target token. The command and readiness gate are unchanged. |
| `ios/Strap/ActivityDeleteReveal.swift` | Delete-reveal animation ignored Reduce Motion. | Disable its animation for Reduce Motion/capture; preserve gesture thresholds and explicit delete action. |
| `ios/StrapWatchExtension/WatchRunningView.swift` | The active research recorder's recording indicator ignored Reduce Motion. | Add a Reduce Motion guard to that animation only. This is not the production Watch screen. |
| New `ios/Strap/ActivityDetailView.swift`, routed from `GPSRunView.swift` | Saved workouts and live HR summaries had no dedicated activity-detail surface in this baseline. | Add a read-only saved-session list/detail route using existing retained metrics, timestamped HR, pause-aware GPS drawing, recorded splits/zone times and the existing TCX writer. Missing values remain unavailable. |

The production Watch composition already uses `StrapDesign` colors, layout tokens, scalable system text, accessibility-size stacked metrics and real inputs. No production Watch redesign or new telemetry was required by this inspection. Its full application/view file was read; its workout and sync implementations were left unchanged.

## Connection state map

There are **16 cases**, not 28 cases, in the actual `BandConnectionPresentation` enum. Battery, wrist, charging, pack attachment and history progress are separate axes; their combinations cannot be represented honestly by inventing extra enum cases. The following table covers every case. The next table covers the orthogonal conditions.

Source: [`BandDevicePresentation.swift`](../../../ios/Strap/Band/BandDevicePresentation.swift), lines 20–113 and 150–170. `BandLink.isConnected` means CoreBluetooth peripheral transport state, not successful acquisition (`BandLink.swift`, lines 1671–1684). Radio availability takes precedence over a remembered connection; explicit failure follows; readiness requires both current transport and confirmed handshake.

| Case | Input evidence | Display / absent-evidence behavior |
| --- | --- | --- |
| unpaired | Radio available, no live link, no saved band, no active connect/search status | No saved band; pairing remains available. |
| disconnected | No live link and a saved band | Disconnected; reconnect action uses saved association. |
| scanning | No live link; status is scanning or deviceFound | Searching nearby; finding an advertisement does not claim connected. |
| connecting | No live link; connecting status | Connecting; no confirmed connection claim. |
| discoveringServices | Live link, no confirmed handshake, discovery setup phase | Discovering services. |
| preparingNotifications | Live link, no confirmed handshake, preparing phase or no setup phase | Preparing band connection. This is also the fail-closed fallback for transport-only connection. |
| authenticating | Live link, no confirmed handshake, authenticating setup phase | Authenticating; detail explicitly waits for acknowledgement. |
| awaitingSystemPairing | Live link, no confirmed handshake, observed system-pairing setup phase | Waiting for Bluetooth pairing; asks user to accept an iOS prompt only if presented. |
| ready | Live link and confirmed handshake; no transfer/save/analysis activity | Connected. This says nothing about whether a fresh HR, RR or optical sample exists. |
| synchronizing | Confirmed live link plus draining, saving or analyzing history | Synchronizing; transfer/save/analysis details remain separate. |
| reconnecting | No live link and reconnect status | Reconnecting; no fresh connected claim. |
| bluetoothOff | CoreBluetooth powered off | Bluetooth is off, even if other fields retain old values. |
| permissionDenied | CoreBluetooth unauthorized | Bluetooth permission denied; existing Open Settings action. |
| unavailable | CoreBluetooth unsupported | Bluetooth unavailable. |
| bluetoothStarting | No central state yet or CoreBluetooth initializing/other transitional state | Waiting for Bluetooth. |
| failed(message) | Observed failed status after radio availability checks | Connection failed; original failure detail retained. |

`BandLink.confirmHelloIfReady()` (lines 3706–3750) requires successful hello exchange, command/data notification readiness, and a connected peripheral before setting `hrBondConfirmed`. A write acknowledgement alone is not treated as acquisition. The new activity label does not loosen this rule. Actual live HR still comes through `LiveHeartRateState.fresh`; recorder cadence still uses `nativeSensorSnapshot.recentStepCadence`.

## Battery, wear, charging and sync map

Sources: [`DeviceSettingsView.swift`](../../../ios/Strap/DeviceSettingsView.swift), status/battery sections; [`BandDevicePresentation.swift`](../../../ios/Strap/Band/BandDevicePresentation.swift), lines 116–170; [`HistorySyncCard.swift`](../../../ios/Strap/HistorySyncCard.swift), lines 9–75. `BandLink.swift` lines 5070–5130 apply real status/hello/pack events and lines 3597–3620 clear connection-local evidence on reset.

| Condition | Binding / evidence | Presentation / unknown handling |
| --- | --- | --- |
| Battery observed and current | `batteryPercent`, `batteryObservedAt`, current link, within existing 30-minute UI age window | Numeric percent; accessible current reading. |
| Battery below 20%, current | Existing `BandBatteryPresentation.isLow` | Low-battery treatment; no low alarm from stale data. |
| Battery observed as zero | Actual `percent == 0` | 0%; remains different from missing. |
| Battery stale, disconnected, or no current-link timestamp | Existing `isCurrent == false` with a retained value | “Last reported level” in settings; “N% last” in activity. No fabricated timestamp. |
| Battery unavailable | No reported percent | Unavailable in settings; no numeric activity battery. |
| Charging confirmed true | Connected plus `observedChargingState == true` | Charging/Confirmed by band; existing battery pulse respects Reduce Motion. |
| Charging confirmed false | Connected plus `observedChargingState == false` | Off; only after an observation. |
| Charging not observed or disconnected | `chargingPresentation == nil` | Unavailable in settings, unknown in research snapshot. |
| Pack attached | Connected plus `batteryPackAttached == true` | Attached. Does not itself imply charging. |
| Pack removed | Connected plus `batteryPackAttached == false` | Removed. |
| Pack unknown/disconnected | Nil or no live link | Unavailable. |
| On wrist | Connected plus `wristState == .onWrist` | On wrist. |
| Off wrist | Connected plus `.offWrist` | Off wrist; no UI-only override. |
| Contact uncertain | Connected plus `.uncertain` | Checking contact. |
| Contact unknown/disconnected | `.unknown` or no live link | Unavailable; research snapshot does not publish stale connected contact. |
| Receiving history | `status == .draining` | Syncing band history; durable record count is separately reported. |
| Saving history | `isSavingHistory` | Saving band history; does not claim completed analysis. |
| Analyzing history | `isAnalyzingHistory`, optional `historyProgress` | Real progress if available; otherwise processing text. No invented completion percentage. |
| History failure | `historySyncError` | Original error; Retry sync only when connection is ready. |
| Last completed sync | `lastHistorySyncAt` | Actual timestamp or No completed sync. |
| Firmware/serial/name unavailable | Optional band metadata | Existing unavailable/fallback labels; no invented hardware identity. |
| Vibration availability | `canTestBuzz` | Existing command gate retained; only touch-target size changed. |

The 30-minute presentation age is an existing UI policy. The separate battery evidence model has its own rules; this patch changes neither. No charging accuracy, battery calibration, wearer detection, acquisition reliability or successful real-world sync is inferred from these UI checks.

## Pairing and welcome review

[`PairDeviceView.swift`](../../../ios/Strap/Band/PairDeviceView.swift) was read completely. `selectedBandIsReady` requires the selected band's ID to match the saved confirmed band and the shared connection presentation to be ready (lines 16–19). Scanning uses actual `discoveredBands`; RSSI is shown only within its existing accepted range. Cancellation stops only a pairing scan started by this view. A Bluetooth bond is labelled separately from handshake readiness; `confirmedBand` is not displayed merely because a transport exists. The actual hardware description WHOOP 5.0/MG is retained. `BandWelcomeView` is in this same file, lines 204–240.

`BandDeviceComponents.swift` already implements shared status icons, wrapping labels, optional battery glyphs, timed freshness updates and Reduce Motion. It was reused rather than duplicated or rewritten. No production connected/scanning/charging fixtures were injected.

## Watch target and feature map

[`ios/project.yml`](../../../ios/project.yml), lines 80–109, selects `StrapWatchApp.swift` for the installed companion and excludes `WatchRootView.swift`. Lines 174–210 define a separate, non-embedded research app using `WatchRootView` and `WatchRunningView`. `WatchPrestartView`, `WatchLiveWorkoutView` and `WatchWorkoutManager` are excluded even from that research target. Those inactive legacy screens were not edited.

| Production surface | Existing binding / action | Missing or paused behavior retained |
| --- | --- | --- |
| Start/retry | `WatchRunView.startPage`, `workout.start()` / `deliver()` | Retry Save for pending finished run; action disabled while busy. |
| Metrics | Actual `WatchRun`, elapsed time, qualified GPS readiness and pace | Unavailable pace/HR remains “—”; paused state distinct. |
| Physiology | Actual HR, calories, cadence, qualified strain | Strain requires existing valid anchors and samples. |
| GPX / offline route | `workout.route`, real breadcrumbs and fix | Import prompt when empty; cached basemap explicitly optional; route geometry preserved. |
| Navigation | `routeProgress`, `upcomingTurn`, `isOffRoute` | Real off-route distance/turn; no simulated fix. |
| Back to Start | Existing `WatchBackToStart.evaluate` and `returnToStart` | Available only with breadcrumbs/fix; retrace and arrived handling unchanged. |
| Pacing / race ghost / finish | Existing gate-qualified evaluations | Existing minimum distance/time requirements retained. |
| Audio and coaching | Real audio output state; existing split/pace/zone/fuel/interval/language settings | Quiet mode remains haptics-only; no audio-route success inferred from UI. |
| Pause/resume/finish | Actual run phase, `canResume`, finish confirmation | Finish-and-save confirmation retained. |
| Local durability / retry | Unchanged `WatchWorkout`, run link, upload ledger | Pending save and Strava failure/retry text retained; no success badge added. |
| Standalone / Always On | Existing standalone target setting; battery policy/luminance | Current refresh and power policies retained; no entitlement changes. |

These are inspected bindings and preserved source, not a physical Watch run certificate. Production `StrapWatchApp.swift`, `WatchWorkout.swift`, `WatchRunCore` and all recording/sync models remain unchanged by this lane.

## Phone activity and history boundaries

`GPSRunView` retains real `WorkoutRecorder` start/pause/resume/end-save/discard actions, idle-timer restoration, actual elapsed/distance/HR/cadence inputs, GPS route, recenter, location selection, export conversion, and fresh-HR checks. The new status row consumes existing presentation objects only. It does not change what is recorded.

There was no `ActivityDetailView` type/file in the baseline. The new screen is now reachable through the **Saved activities** toolbar action in `GPSRunView`. It lists `WorkoutRecorder.savedWorkouts` with saved phase and existing `AppStore.liveActivities`, without writing records or changing history. Constructors `ActivityDetailView(workout:)` and `ActivityDetailView(live:activeCalories:)` also allow existing parent routes to open the same screen. Legacy summary calories use the existing `AppStore.activeKcal(for:)` getter; no new physiological formula is introduced.

`WorkoutSession` provides active duration, saved distance/average and maximum HR/calories/strain, optional steps/cadence, HR timestamps, GPS fixes, pauses and splits. The detail uses those fields directly. `LiveActivityRecord` provides summary HR, duration and saved zone times, but has no GPS route, individual HR timestamps, activity strain, steps or cadence. Those absent values remain unavailable; a trace cannot be reconstructed from an average HR. The new HR drawing places individual samples at their real timestamps without joining gaps. GPS drawing splits on explicit saved pauses, invalid/out-of-window/nonmonotonic fixes and gaps over 15 seconds; that display-only convention matches the existing Watch route gap. Neither drawing changes stored distance, pace or physiology.

Detail export calls the existing `StravaTCXExport.write` implementation, which validates completed sessions and actual retained GPS/HR samples. Errors remain visible and original records remain intact. Existing `StravaIntegrationView` in `ImportHistoryView.swift`, Watch FIT and the existing GPS export conversion are retained. Home's activity summaries and the existing `ActivityLoggerView`, `ManualActivityHistoryView` and `ManualActivityRevisionsView` edit/merge/revision paths were inspected and left intact by this lane.

## Reproducible checks and capture entry points

`check_device_presentation.py` compiles the **exact existing Foundation-only declarations** of `BandStatus` and `BandDevicePresentation`; it does not transcribe the state mapping. The BandLink extension and Bluetooth runtime are deliberately outside this standalone executable.

```sh
python3 docs/research/ui_parity_v3/check_device_presentation.py \
  --swift-compiler /path/to/swiftc \
  --output docs/research/ui_parity_v3/device_presentation_checks.json
```

Observed result on Swift 6.0.3, Linux: **31/31 scenarios passed**: 16 real connection cases, three contradictory/insufficient-evidence cases and 12 battery cases. Raw labels, readiness flags, source hashes and compiler identity are in [`device_presentation_checks.json`](device_presentation_checks.json). These inputs are synthetic presentation fixtures; they establish neither hardware behavior nor SwiftUI rendering.

`check_activity_presentation.py` similarly compiles the exact saved-session declarations and new display helpers. It passed **13/13 checks** for pause/gap/invalid-point route segmentation, timestamp-preserving HR selection, missing-domain handling and duration formatting. It omits the unused CoreLocation import for Linux; the data/helper declaration bodies are unchanged. Reproduce with the same command shape and `--output docs/research/ui_parity_v3/activity_presentation_checks.json`.

The checker also validates the separate `VisualCaptureFixtures.savedActivity(captureMode:includeSyntheticRoute:)` factory against the exact model declarations and capture-flag source. The factory exists only under `#if DEBUG`, rejects absent capture flag or explicit false opt-in, and returns a labelled, memory-only synthetic session. It has 72 HR samples, a saved 5-minute pause, a separate missing-HR interval, and optional 148-point generated GPS coordinates near the public 0°, 0° origin. The optional route splits into `[60, 33, 55]` points. Default capture omits the map route to avoid map-tile variability. No AppStore/WorkoutRecorder mutation or persistence is involved. Release compilation excludes the fixture. Constructor/guard execution passed; native rendering remains a separate check.

Swift frontend syntax parsing passed for the five modified/new device/activity/research-Watch source files. `git diff --check` passed for this lane's files. Linux parsing cannot replace Apple SDK type checking or native UI screenshots. Existing native `BandDevicePresentationTests`, `WorkoutRecorderTests`, `GPSRunExportTests`, `WatchRunTests`, `WatchEliteNavigationTests` and `WatchFinishPredictionTests` remain relevant gates; their source presence is not recorded as an execution pass here.

| Surface | Existing launch/navigation | Capture anchors / limitations |
| --- | --- | --- |
| Welcome | `--no-design-preview --preview-welcome --visual-capture` | `welcome.pair`, `welcome.continue`. |
| Device settings | `--design-preview --visual-capture`; Home `home.deviceSettings` | `deviceSettings.connectionStatus`, `deviceSettings.pair`; simulator's actual empty radio state. |
| Pairing | Device Settings → Pair a device | `pairDevice.scan`, `pairDevice.connectionStatus`, `pairDevice.done`; real scan/selected/confirmed state required for latter states. |
| Sync | More `more.connectionSync` | `connectionSync.status`, `historySync.title`, `historySync.retry` when applicable. |
| Activity prestart | Home **START ACTIVITY** button → presented GPSRunView | `running.prestartMap`, `running.prestartStatusCircle`, `running.activityPicker`, `running.trackRouteToggle`, `running.startActivity`. |
| Activity picker | `running.activityPicker` | `running.activityPicker.overlay`, `.search`, `.category.<name>`, `.item.<rawValue>`, `.empty`. |
| Live activity | Actual recorder start | `running.liveHR`, `running.hrZoneBar`, `running.nativeCadence`, new `running.connectionStatus`, new `running.bandBattery`, `running.recenterMap`. Actual HR/GPS cannot be invented for capture. |
| Saved activity list/detail | `running.history` toolbar → `running.savedActivities` → recorded or live row | `running.savedWorkout.<UUID>` / `running.savedLive.<UUID>`; detail `activityDetail.screen`, `.duration`, `.strain`, `.calories`, `.averageHR`, `.maximumHR`, `.distance`, `.steps`, `.cadence`, `.heartRate`, `.route`, `.prepareExport`, `.shareExport`. |
| Production Watch | Installed StrapWatch app → Start Run/Route Preview/Coach & Anchors | No existing deterministic launch fixtures for run/GPS/pause/off-route/charging. Physical run or explicitly isolated test presentation is required. |

Existing flags do not provide deterministic connected, scanning, charging, on-wrist or running hardware states. These remain a **hardware-state runtime fixture blocker**, not a passed capture matrix. No such state was simulated in production. A populated saved-activity detail now has a separate DEBUG-only factory for the capture route; its caller must require both design preview and visual-capture mode. It supplies labelled sample data directly to the real view rather than seeding saved history. Native screenshot execution of that route is still required.

Native acceptance should capture narrow and large iPhones, normal and accessibility text, Reduce Motion, light/dark appearance, long authentication/failure text, stale/missing battery and controls while paused. Physical-band acceptance must cover acknowledgement pending → confirmed connection → fresh HR separately, pack attachment without charging, charging state received late, wrist uncertainty and failed/retried sync. Physical Watch acceptance must cover GPS loss, offline GPX, turn/off-route/back-to-start, audio route changes, pause/resume, interrupted run recovery, durable finish and repeated transfer without duplication. No physical-band, Watch, App Store parity or pixel-exact result is claimed by this lane.
