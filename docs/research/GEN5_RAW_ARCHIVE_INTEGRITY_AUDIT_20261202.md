# Gen5 raw archive and synchronization audit — 2026-12-02

Status: **code-path inspection, not device validation**. Baseline main `c52be43d`. This document is research-only; it does not change production decoding or scoring.

## Verified code-path observations

1. `CaptureWriter.chunk` and `CaptureWriter.frame` enqueue raw JSONL records on one serial queue. `flushToDisk` drains buffered writes and calls `FileHandle.synchronize()`; a write/sync failure returns false.
2. `BandLink.persistHistoryChunk` performs raw `flushToDisk`, then SQLite `persistChunkReportingProgress`, then queues `historicalDataResult` ACK. Either persistence failure stalls ACKs. The callback checks writer identity and active drain. This is a **positive archive-before-ACK invariant**, not evidence of the claimed NOOP-style ring-buffer eviction.
3. Historical R20/R21/R26/R16 may be consumed by diagnostic routes before V18 summary decoding. The early return does not itself lose the raw notification because `handleChunk` and `handleFrame` enqueue raw data before routing. The durable raw capture is a JSONL file, not the V18 SQLite summary table.
4. `seenRecordIndices` deduplicates V18 samples by `recordIndex` alone, after the non-V18 early-return path. Confirm record-index reset/wrap behavior across device reconnects and history drain boundaries before modifying this logic.
5. Python `RecordHeader.timestamp` uses `unix + subsec_q15 / 32768.0`. V21 decodes independent accel/gyro counts. V26 is 25 codes (anchor plus 24 deltas) with saturated delta rails treated as partial records.

## Not yet established

- No observed STRAP data loss due to raw archive eviction, no measured high-rate R20/R21 throughput under long history drains, and no verified silent drop of a future-dated raw record.
- No hardware-derived proof of cross-stream R16/R20/R21 timestamp equality on this user's firmware.
- No claim that the synthetic tests establish WHOOP metric parity or fix the sleep #432 WASO / awake-in-bed blockers.

## Required follow-up acceptance

- Reproduce R20/R21 flood plus R16/R22 retention with a real or faithfully replayed CRC-valid stream; confirm raw JSONL before ACK and across reconnects.
- Force raw write failure and SQLite failure; assert no history trim ACK, and retry without lost or duplicated biometric records.
- Verify a misclocked but CRC-valid record remains in raw capture with an explicit rejection reason in derived metrics.
- Run new Python regression tests, algorithm-freeze, all six protocol matrix jobs, native iOS IPA and watchOS checks. Record exact head SHA and artifact evidence before merging.
- Keep #432 draft until its original 30,388-row CSV and awake-in-bed negative control meet functional acceptance.
