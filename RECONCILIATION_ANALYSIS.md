# WatchOS Running Implementation Reconciliation Analysis

## Overview
Two competing implementations exist in `ios/StrapWatchExtension/`:
- **HealthKit-native (RETAINED)**: `WatchRunningRecorder` (518 lines) + `WatchRunningView` (457 lines)
- **CLLocationManager-based (DEPRECATED)**: `WatchWorkoutManager` (1169 lines) + `WatchLiveWorkoutView` (950 lines)

## Feature Comparison

| Feature | WatchRunningRecorder (Native) | WatchWorkoutManager (Duplicate) |
|---------|------------------------------|--------------------------------|
| **HealthKit Integration** | ✅ `HKWorkoutSession` + `HKLiveWorkoutBuilder` | ❌ Direct `HKHealthStore` only |
| **Workout Persistence** | ✅ Native HealthKit workout save | ✅ Custom `WatchWorkoutSession` + JSON |
| **Crash-State Restoration** | ✅ Every 5s to UserDefaults, restores <1hr | ✅ Similar timer-based persistence |
| **Biometric Algorithms** | ✅ Keytel calories, TRIMP strain (frozen) | ✅ Same algorithms (duplicated) |
| **GPS/Location** | ✅ `CLLocationManager` delegate | ✅ `CLLocationManager` delegate |
| **Off-Route Detection** | ❌ Not implemented | ✅ 25m threshold, turn guidance |
| **Race Ghost** | ❌ Not implemented | ✅ Full ghost with projected finish |
| **GPX Import** | ✅ `GPXRouteParser` (Douglas-Peucker) | ✅ `WatchGPXImporter` + `WatchRouteStore` |
| **Battery Awareness** | ❌ Not implemented | ✅ Low-power throttling |
| **Digital Crown** | ✅ Page navigation | ✅ Page navigation |
| **Haptics** | ❌ Not implemented | ✅ WKHapticType for events |
| **Map Page** | ✅ Basic route polyline | ✅ Full MapKit with imported route, turns |
| **Heart Rate Zones** | ✅ Karvonen zones from profile | ✅ Same + visual zone bar |
| **Test Coverage** | ✅ 24 tests in `WatchRunningRecorderTests` | ✅ Tests in `WatchWorkoutTests` |

## Key Differences

### WatchRunningRecorder (HealthKit-Native) - RETAINED
- **Strengths**: Proper HealthKit workout integration, frozen algorithm compliance, simpler architecture
- **Gaps**: No off-route detection, no race ghost, no turn guidance, no battery awareness, no haptics

### WatchWorkoutManager (CLLocationManager) - DEPRECATED
- **Strengths**: Complete navigation stack (off-route, turns, back-to-start), race ghost, battery awareness, haptics
- **Issues**: Duplicate biometric logic, custom workout persistence (not HealthKit-native), larger codebase

## Reconciliation Plan

### Phase 1: Enhance Retained Implementation (WatchRunningRecorder)
Add missing features from duplicate to native implementation:
1. **Off-route detection** - Add 25m threshold check in `locationManager(_:didUpdateLocations:)`
2. **Turn guidance** - Parse GPX for turn points, add `nextTurn` / `distanceToNextTurn` properties
3. **Race ghost** - Add `WatchRaceGhost` struct, compute projected finish in `tick()`
4. **Battery awareness** - Monitor `WKInterfaceDevice.batteryLevel`, throttle GPS/HR in low power
5. **Haptics** - Add `WKHapticType` for start/pause/lap/finish events
6. **Back-to-start bearing** - Compute bearing from current location to route start

### Phase 2: Enhance WatchRunningView
1. **Map page** - Add imported route overlay, turn indicators, off-route warning
2. **Race ghost page** - Conditional page when ghost active (like WatchLiveWorkoutView)
3. **Battery indicator** - Show in timer header

### Phase 3: Remove Duplicate Code
Delete deprecated files:
- `WatchWorkoutManager.swift`
- `WatchLiveWorkoutView.swift`
- `WatchGPXImporter.swift` (keep `GPXRouteParser`)
- `WatchRouteStore.swift` (merge into `GPXRouteParser` or `WatchRunningRecorder`)
- `WatchPrestartView.swift` (if not used elsewhere)
- `WatchWorkoutHistory.swift` (use shared `WorkoutHistory`)
- `WatchCalories.swift` (use shared `Calories`)

### Phase 4: Update Dependencies
- Update `WatchRootView` to use enhanced `WatchRunningView`
- Update `WatchAppState` if needed
- Ensure tests pass for enhanced native implementation

## Files to Keep (HealthKit-Native Stack)
```
ios/StrapWatchExtension/
├── WatchRunningRecorder.swift      ← ENHANCE with navigation features
├── WatchRunningView.swift          ← ENHANCE with ghost/map pages
├── GPXRouteParser.swift            ← KEEP (Douglas-Peucker simplification)
├── WatchConnectivityManager.swift  ← KEEP (iPhone↔Watch sync)
├── WatchAppState.swift             ← KEEP (app coordinator)
├── WatchCalories.swift             ← REPLACE with shared Calories
├── StrapWatchExtension.swift       ← KEEP (extension entry)
├── Info.plist / entitlements       ← KEEP
```

## Files to Remove (Duplicate Stack)
```
ios/StrapWatchExtension/
├── WatchWorkoutManager.swift       ← DELETE
├── WatchLiveWorkoutView.swift      ← DELETE
├── WatchGPXImporter.swift          ← DELETE (use GPXRouteParser)
├── WatchRouteStore.swift           ← DELETE (merge route storage)
├── WatchPrestartView.swift         ← DELETE (or move to iOS if used)
├── WatchWorkoutHistory.swift       ← DELETE (use shared WorkoutHistory)
```

## Shared Types (Already Unified)
```
ios/Shared/WatchShared/SharedTypes.swift
- WorkoutPhase, WorkoutMetrics, WorkoutSplit
- ActivityKind, WorkoutRoutePoint, WorkoutSession
- Calories (Keytel), Karvonen zones, HRZone
- WorkoutHistory, GPSRunHistory
```

## CI Verification
- `build-test-watchos` job in `.github/workflows/ios.yml` ✅
- Runs on `macos-15` with Xcode 26 (watchOS 11)
- Tests: `WatchRunningRecorderTests` (24 tests), `GPXRouteParserTests`, `WatchWorkoutTests`

## Next Steps
1. Enhance `WatchRunningRecorder` with off-route, ghost, battery, haptics
2. Enhance `WatchRunningView` with ghost page, improved map
3. Remove duplicate files
4. Run CI to verify build-test-watchos passes
5. Compare against PRs #351, #362, #364 when available