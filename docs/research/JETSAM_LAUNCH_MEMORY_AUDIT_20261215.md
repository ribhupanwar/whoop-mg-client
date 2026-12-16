# Jetsam investigation: cold launch and snapshot pressure (2026-12-15)

Baseline: `697cb8d4fe4464f82d1b10fb623055d00070b0dc`. Source inspection only; no device allocation profile or native build yet.

## Findings

- RootView's active scene callback calls historyForegroundDidBecomeActive, schedules a detached daily backup check if enabled, then refreshes the health widget. DailyLocalBackup checks due status before dictionaryRepresentation; if due, it materializes all preferences and calls the same exporter used by manual export. This is a possible automatic-relaunch trigger, not a proven cause.
- BandLink initialization decodes saved metrics and the legacy RR preferences array and sends the latter to importLegacyLiveRR. HistoricalArchiveWriter also owns a decoded hydration window and pending revision/RR writes. A failed persistence path can retain pending work. Do not drop uncommitted records or silently truncate migration inputs.
- BackgroundPreferencesWriter submits each snapshot to a serial dispatch queue. Slow encoding or vault writes can retain multiple queued values. This patch isolates per-work-item autoreleased temporaries and reports queue pressure; it does not cap the queue or discard evidence.
- HistoryTransferEngine already provides phys_footprint sampling. BandLink already observes memory warnings and releases certain history caches. Reuse the existing resource sampling instead of creating a competing telemetry implementation.

## Implemented

- Fixed-size, per-process startup trace; atomic checkpoint file, previous-process rotation, first occurrence per stage. The next launch relays prior stages to the existing diagnostic log. Captures only wall-clock time, app PID, stage and process footprint, not personal measurements.
- Checkpoints bracket pending restore, AppStore creation, foreground work, and the first automatic daily-backup check. A return marker is not proof that a backup succeeded.
- Preferences writer work-item autorelease pool and exponentially spaced backlog logs. Every write, removal and completion remains in order, including vault preservation. No new coalescing.
- Three native test cases for trace persistence, bounded repeated callbacks, and I/O failure.

## Validation and outstanding work

- No edits to protected/shared physiological paths listed in docs/algorithm-freeze.json. No data, backup-format, BLE, or metric algorithm changes.
- Avoid overlap with #643 and #493 and the separate exporter refactor. The first confirmed missing completion marker narrows a time interval only; it cannot identify the actual allocation.
- Native CI, repeated cold launches, enabled/disabled or due/not-due backup comparisons, and Instruments allocation traces remain required. The daily export and startup migration/hydration require their own implementation and data-integrity validation. Do not claim a Jetsam fix or device memory improvement from this patch alone.
