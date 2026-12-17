# Exact incremental work reuse and bounded checkpoint inputs (2026-12-16)

## Audit
DailyAnalysis already saves exact DayMetrics and incremental feature checkpoints, but materialized raw rows and hashed the identical dependency set twice per day. Any feature checkpoint miss allocated ENMO timestamps, values and prefix counts for the entire retained archive. The full coordinator also computed provisional legacy stress results before overwriting them using reconciled calibration and sleep exclusions. SleepDetect uses global awake-HR median and gravity coverage: a tail-only detector could change earlier sleep bounds.

## Implementation
- Merge overlapping inclusive day/night dependency intervals into non-overlapping ordered ArraySlices; the original canon-v1 fingerprint byte stream and context are unchanged. Hash once for the two namespaced values. Cache hits do not materialize day rows. Count actual hashed rows in telemetry.
- Assess ENMO only across the requested day range, with the original first-valid-per-second rule, summation order and immobility threshold. No prefix arrays covering unrelated days. Skip unused feature checkpoint work if neither storage nor observer requests it.
- Cache the whole-window SleepDetect output only for exact canonical row digest, ordering, full calendar, OS, detector/session recipe and build stamp. Changes always recompute; cancellation does not publish or save a partial detector result. Cache-hit tracing explicitly marks reuse rather than repeating gate traces.
- The full coordinator defers three intermediate legacy stress outputs it always replaces later. Default CaptureSummary callers retain original behavior. No physiological formula, sample limit, calibration rule or sleep window changed.
- Fingerprint loops check cancellation at bounded intervals, preserving morning-scoring priority.

## Validation
Six additional native regression tests verify old and sliced digest compatibility, overlap/duplicate row order, exact ENMO values, one-day append reuse after reopen with equal full recalculation, detector cache invalidation, and unchanged summary fields when intermediate stress work is deferred. Native CI and iPhone memory measurement remain pending. Full tail-only canonical analysis is deliberately not activated: global detector and baseline dependencies still require re-evaluation when raw inputs change.

Local reference-model comparison passed 1,000 randomized interval/ENMO cases with duplicate timestamps, missing or nonfinite values and gaps; Python reference parity is not a native Swift build or retained-device replay.
