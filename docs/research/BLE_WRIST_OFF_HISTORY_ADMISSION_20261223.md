# Wrist-contact and history transfer admission

Reviewed 51b0122aa51df3184f73500cdd208715434f8f80, independently
from current-main 0b0d5fcfd9d42e927cc9288a1110b1c0f29fa37b.
The rejected commit inserted an unconditional explicitOffBody check inside
startDraining, after the connected/authenticated entry guard. Contrary to
its message, readHistory, requestUrgentSync, retryHistorySync and continuation
reach the same function. A wrist-off event blocks them all in that candidate.
The branch also includes unrelated #693 changes; none are imported here.

## Evidence boundary

- Retained WHOOP iOS 5.80.2 analysis in
  [DATA_PROVENANCE_FORENSICS](whoop_5802/DATA_PROVENANCE_FORENSICS.md)
  establishes off-wrist sleep/Recovery validity and the put-on-strap UI;
  it does not establish a restriction on downloading previously stored history.
- [SENSOR_QUALITY_FORENSICS](whoop_5802/SENSOR_QUALITY_FORENSICS.md)
  and [the history-vs-main audit](STRAP_HISTORY_VS_MAIN_GAP_AUDIT_20261121.md)
  associate 0x09/0x0A with contact state and live optical acquisition.
- No retained result reviewed here establishes that WHOOP's history request
  must be suppressed off wrist. The original binaries and a paired off-wrist
  physical replay were unavailable in this Linux workspace.

Outcome: do not introduce the proposed deferral. Preserve current main's
separate physiological wear gating and existing automatic pacing/backoff,
authenticated range/clock preflight, persistence and trim proof. No new
wear-dependent pending flag or restart path is warranted. Existing reconnect
and process recovery paths remain unchanged.

## Regression

The native XCTest invokes readHistory, urgent sync, manual retry, and the
shared startDraining admission for a new/continuing transfer after decoded
0x0A; it repeats after 0x09 and rejects an unauthenticated continuation.
The DEBUG-only probe supplies simulated transport readiness and stops at
the original insertion point before clock, background, persistence or
command emission. This is an admission test, not a simulated completed
transfer or a real-device claim. In release builds the probe is absent;
the real transport guard, later clock/readiness gates and ACK logic are
unchanged. The historical bad guard would prevent the first five expected
admissions at that point.

Native execution requires the iPhone simulator CI; no Xcode runtime is
available in the isolated Linux environment. Do not claim real-band
off-wrist sync parity from this regression.

## Backlog/reconnect claims (ef8dc1a2)

The combined branch's test_large_backlog_and_reconnect.py is not imported:
the same parser instance is used for purported reconnects, zero bytes
do not represent connection-generation callbacks, replay into a fresh
decoder does not restore a durable checkpoint, and the purported
transaction case has no SQLite transaction. Its RSS delta omits setup,
can miss the process high-water mark, and can silently report zero.

Current main already contains these stronger, native cases:
- BandConnectionLifecycleRegressionTests:
  testStaleCallbacksOnSamePeripheralRejectedAndCommandPriorityProtectsInFlightAck
  (actual generation gate; not a physical CoreBluetooth callback replay).
- HistoryZeroDataLossRegressionTests:
  testBandLinkProductionCommandEmissionWithholdsHardwareAckOnIncompleteBurst,
  testBurstReceiptFailureRollsBackHistoryAndTokenTogether, and
  testFirmwareResetWraparound25kIncrementalEvictionAndCarbonSleepPreservation
  (production command path, SQLite failure and real bounded drain buffer/writer
  respectively; 25,000 synthetic records, not whole-process peak memory).
- HistoryDatabaseTests:
  testChunkWriterCommitsBeforeCompletionAndSurvivesReopen;
  HistoryCorruptionEvidenceTests includes WAL-only data preservation and
  interrupted rebuild/promotion.

Supplement with testLateCheckpointWriteFailureKeepsPriorDurableBatchAcrossReopen:
an independent SQLite connection installs a late checkpoint UPDATE trigger
that aborts the production commit after row and token staging. The test closes
and reopens the database to verify rollback to the prior batch, then checks
one successful retry and zero duplicate inserts. It is not a process-kill
or hardware test. Existing coverage is retained unchanged.

The optional synthetic parser benchmark is run in a fresh process:
`python3 -m tools.benchmark_synthetic_ble_parser_backlog --records 128000`.
Local Linux receipt: 128,000 records, 7.171 seconds, 17,849.8 records/s,
100,000 retained dedup keys and 29,401,088 bytes peak process RSS
(including interpreter, decoder construction and replay). Unsupported
platform RSS is null, not zero. This does not certify iOS memory,
reconnect, persistence, or physical performance.
