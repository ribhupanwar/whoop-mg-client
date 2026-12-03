# HyperSync V3 phase 1 — durable fast path
- Remove redundant periodic recent-history reloads while sealed chunks are already durable; never schedule periodic reload ahead of pending ACK. Explicit foreground checkpoint remains.
- Skip re-inserting the contiguous successfully committed prefix at drain finish; retry the unsaved tail. Original raw flush before SQLite transaction before ACK invariant unchanged. No ACK coalescing, fake progress or firmware changes.
- Increase capture buffer from 64 to 256 KiB; explicit fsync still occurs at every protocol trim boundary. Reuse hex lookup; linear buffered JSONL scan and direct hex decode.
- Display measured average history characteristic receive KB/s and contiguous committed V18 count; not estimated completion percentage.
- Not yet a fully bounded drain or 10M record stress test. CapturedSamples and dedup set still grow over a drain and recovery retains records in memory. Binary archive, bounded spill/replay, incremental analytics and physical BLE throughput require separate validation. No hardware speedup measured. Test existing CaptureWriter, HistoricalCaptureRecovery, HistoryDatabase and history lifecycle suite on native CI.
