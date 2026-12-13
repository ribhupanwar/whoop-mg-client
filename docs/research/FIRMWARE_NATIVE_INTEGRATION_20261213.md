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

## Direct sensor frame writer follow-up

ARM Thumb frame writer file offsets: R18 0x4f294, R20 0x4f56c,
R21 0x4f694, R26 0x4f79e, R22 0x4f7e0, R17 0x4f83a, R16 0x4f9c8.
The static rebased addresses add 0x49000. R22 final writer copies exactly
0xa3 bytes from the same internal +0x314 body written by the tag builders;
this resolves the previous missing envelope link. The two tag-3 loops
0x68920..0x68946 and 0x68950..0x68976 each write 23 signed delta words.
Swift and Python now reconstruct only the 24-sample written prefix per
window and preserve inner words 65..66 and 117..118 separately. No raw
record is modified; no claim that the two extra words are always zero.

R20 writer selects a substitute source for block index 3 when its primary
count is zero, setting header bit 0 (0x4f67a) and redirecting the two raw
sample reads (0x4f686..0x4f692). Its leading block marker comes from a
separate internal metadata byte. Include the header route bit in the
fourth block's optical continuity identity, preserving other blocks.
R21 writer independently confirms 100 Hz fields, range codes 3/5,
separate counts, and six fixed 200-byte array copies; no new physical
scale is inferred. R26 copies its internal 72-byte record; ECG writers
confirm R17 100-slot and R16 500-slot storage and independent counts.

Live R20 Type-43 frames now feed a separate connection-local instance
of the existing bounded pulse verifier, with only aggregate counters and
last accepted candidate retained in the published diagnostics. Reset on
link reset or invalid R20 input; no live-to-historical metric mixing.
An independently reassembled 160,000-byte physical capture prefix yielded
16 R20 records, all 15 adjacent index/time transitions contiguous and
one attempted 12-second window with no accepted pulse; no invented value.
New decoder and live route tests await full CI.
