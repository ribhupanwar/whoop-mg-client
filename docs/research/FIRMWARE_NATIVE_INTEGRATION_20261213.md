# Firmware findings: native pipeline integration

Consolidates PRs #626, #627, #628 and #629 on the current main after
Sensor Intelligence V2 (#591) and Ghidra tooling (#620) were merged.
Each carried file was compared against the original base and current main
before consolidation; no concurrent modifications are overwritten.

## Production transport hardening

The native FrameReassembler now consumes a *complete*, inbound,
header-CRC-valid, payload-CRC-valid AA02 envelope as an unsupported unit.
No inner bytes are emitted or scanned as nested AA01 records. Existing
unsupported/bad/dropped counters remain nonzero; BandLink.recordReassembly
therefore continues to quarantine affected history bursts, and raw capture
retention is unchanged. Invalid candidates still use the existing resync
path, not their untrusted length; partial candidates use the existing
timeout and buffer bounds. This is not format-2 message support and does
not authorize firmware or authentication operations.

## Native sensor diagnostics

NativeSensorSnapshot.build carries byte 97, unsigned bytes 98/99, signed
bytes 100/101 (including -128 sentinel), status words and state groups
from the existing V18 sample, preserving the original observation time
and older Codable snapshots. It does not fabricate missing auxiliary
fields or change calibrated/scored metrics. Existing Health diagnostics
show the raw bytes with the existing measured-sample freshness label.

NativeDeepTelemetry.ingest attaches the pinned-writer R22 raw shape
comparison to its bounded latest-record diagnostic state. Tag 3 exposes
23 deltas per window and two separate unassigned words as a comparison
only. Tag 6 retains raw metadata and axis bits. Older records do not
overwrite newer observations; unknown subversions clear the comparison.
The generic decoder, its sample counts, physical scaling, archive
contents and physiological consumers remain unchanged. Health diagnostic
text labels the reference layout and lack of provenance. No Golden
dashboard/layout change.

## Tests

Four new Format2QuarantineTests and the three existing R22 static evidence
XCTests were compiled and run in an isolated Swift 6.2/Linux build using
the exact modified Gen5Frame and existing checksum sources. Seven passed.
The new native snapshot/drain integration tests and full iOS build are
CI-dependent. Prior isolated Python tests remain included. Current band
firmware is not independently matched to the pinned 50.41.1.0 image.

The static map inspector, Python frame length bounds, R22 Python raw
decoder, format-2 offline inspector and R18 per-cohort CRC archive audit
from the four preceding PRs are retained. No physiological changes or
manufacturer security gate changes.
