# RR startup and background persistence (2026-12-16)

- Keep the UI's existing 3,600-entry diagnostic limit at startup as well as during live collection.
- Small preference payloads (up to 1 MiB) use the original JSON decoder. Oversized input is streamed as individual objects from the original Data, with a fixed-size diagnostic ring and 256-row SQLite batches. No original rows are trimmed before migration; the migration receipt and all rows commit atomically.
- Raw preferences remain unchanged until migration succeeds. A malformed input fails closed; new records use the existing durable retry spool rather than marking an incomplete legacy import complete. Original bytes are retained for repair.
- The app background task now waits for an archive RR queue barrier and the preferences writer queue even when the latest notification buffer is empty. iOS can still revoke the background lease.
- The startup diagnostic scan is still synchronous and the encoded UserDefaults blob is materialized by Foundation. This is a decoded-memory improvement, not a measured launch latency or peak-RSS guarantee.
- Fix the test fixture's nonoptional sleepHours value (0 for awake); no production metric behavior changes. Prior exact-head CI: algorithm guard passed; watch build passed; protocol matrix 5/6 (single timing assertion); iOS/visual compile failed on the fixture.
- Added large-input migration, malformed-input rollback, and queue-barrier regression tests. Native test execution and device-memory validation remain required. No protected algorithm changes.
