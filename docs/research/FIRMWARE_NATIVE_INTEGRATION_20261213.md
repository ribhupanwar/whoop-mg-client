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

## R18 optical status and quantizer correction

Direct writer packing at file 0x58038..0x580a4 (rebased 0xa1038)
constructs the status words later written at R18 inner 67/69/71. Bits
4..5 and 6..7 originate in independent two-bit fields (+0x20 and +0x24
of the per-channel structure). Bits 8..11 come from +0x1c; four high
bits are assembled from separate bytes +0x21c..0x21f. Do not assign new
physical meanings. The non-reporting branch returns 0x0c00 | channel,
with possible bit 2 for channel 2 (0x0c06). These exact patterns can
collide with an active word, so they prove neither absence nor clean
status. Swift/Python retain positive qualified saturation flags and
return unknown rather than false for incomplete/ambiguous status.
Existing SpO2 admission guards use != true and remain unchanged; the
more conservative tri-state can distinguish duplicate diagnostics.
The old combined nibble accessor is retained for compatibility.

The unsigned optical producer 0x5a116..0x5a14e multiplies the selected
source float by literal 0.03125 (0x5a37c) then calls the unsigned
quantizer with shift 8 at 0x5fb3c. Net scale = 8; the writer clamps
and truncates to 0..255 before swapping A/B wire order. Finite source
bounds are [code/8,(code+1)/8) for interior codes, below 0.125 for code
0, and >=31.875 for 255. Endpoints are censored, never interpreted as
exact values. Physical units not established. The signed producer
0x5f9d0 computes 20 * log10(abs(source)+~1e-10), supported by direct
math routine at 0xac018/0xac574 and constants at 0xac61c..0xac627
(log10(e), split log10(2)). Preserve the existing signed raw codes
and explicit paired 0x80 sentinel; no new clinical quality threshold.

R18 step writer directly establishes normal/override branches at
0x4f34c..0x4f49e. RR producer at 0x58690 caps at four declared words,
scales by 1000 and adds 0.5 before unsigned conversion. Current RR
range checks and interpretation remain unchanged. Inner 28..31 come
from the auxiliary status word; producer 0x58c10..0x58c22 can OR bit 7,
so its absence in earlier captures must not be a universal requirement.
Keep legacy packedRRRaw name as an alias, not an interval decoder.

Independent reassembly of post-firmware-research.log: 133 CRC-valid
frames, including 46 exact R18; zero header/payload failures, 94
resync-discarded bytes and seven pending bytes. 46/46 had the
non-reporting-compatible pattern in slots 1 and 2; all 46 had previously
been classified negative. All become unknown, no positive flags were
present in this bounded capture. Zero contact/state mirror mismatches,
no unexpected step override or nonzero alternate counter with override
off, and zero nonzero upper cadence byte. No archive-wide extrapolation.

12 isolated Swift checks and four isolated Python unittest cases for
the status/quantizer definitions passed, including all 254 interior
codes and ambiguous words. Added full decoder and native snapshot
regressions await current-head CI. No new measurement, archive rewrite,
physiology formula change, or firmware security modification.

## R21 rail qualification and ECG writer follow-up

R21 writer 0x4f694..0x4f79a sets peripheral 4, nominal accel/gyro
rate 100, range codes 3/5, and zeros six gyro-prefix bytes at inner
626..631. Counts and flags are copied independently; fixed arrays have
200-byte capacity. Swift/Python compare this shape without rejecting
different metadata or claiming physical calibration.

Independent replay of a 160,000-byte IMU log prefix: 33 complete
CRC-valid frames, 25 R21, 25/25 fixed-field matches, counts 100/0 once,
99/99 once, 100/100 23 times; zero accel rail vectors and four
negative gyro rail vectors in one block. No CRC failures, discarded
protocol bytes or pending bytes in the complete retained prefix.

The existing accel rail detector now qualifies live motion, persisted
historical summaries, classifier and gait input. Gyro remains independent.
Legacy summaries decode optional assessments as unknown; the v4 bounded
source-scoped cursor replays retained raw history. Merge can restore either
missing assessment independently, without inventing conflicts or losing a
known count. Existing conflicts remain unqualified. The gait window breaks
on a clipped record without changing previously credited steps. Python
counts vectors at both signed endpoints, and the Windows verifier reports
both endpoints separately. Legacy negative component count stays intact.

R17 writer 0x4f880..0x4f8cc assigns inner byte 20 from +0xcf; R16
0x4fa1e..0x4fa5e skips it. It may be initialized elsewhere; keep R16 raw
byte opaque rather than treating it as live HR. R16 packing of signed
18-bit codes and flag 6/7 is confirmed by 0x4f954..0x4f99a. Complete
212,071-byte ECG log replay yielded 71 CRC-valid frames including 22 R16
and 22 R17, with all 44 header flag patterns matching their writer;
all byte-20 values were zero. Replay had 94 discarded bytes and seven
pending bytes; no whole-stream completeness claim. Native diagnostics
use raw labels, with no voltage or clinical interpretation.

11 isolated Swift assertions of summary/qualification and merge behavior
passed on a reduced harness. The added native database/gait/ECG and
Python integration regressions await current-head CI. Raw archive and
physical scales remain unchanged; motion qualification changes which
inputs reach existing consumers, not their formulas.

## R26 producer and waveform coverage parity

The writer at file 0x4f79e copies 72 bytes from internal +0x3b8 to
inner 3..74; alignment byte 75 is outside this body copy. The producer
at 0x693d8..0x69520 stores a 40-entry ring with 0x48-byte stride; a
counter increments at 0x690a0..0x690a4 when starting the collection.
It stores the absolute source word and exactly 24 adjacent differences
(0x69488..0x694a6). The difference is clamped at signed 16-bit rails;
neither rail proves the true difference exceeded the representable
range. The R26 byte 73 is copied from internal +0x208 (the field
packed into R18's primary two-bit group), not the whole packed R18 byte.
Inner byte 74 is a separate firmware-produced decision at 0x694be..
0x694c8; its source routine includes motion/state gates and conditional
shape checks. Do not infer clinical quality, calibrated wavelength,
or a new physical scale from this bit. Retain unexpected codes.

Swift reconstruction exposes the unambiguous prefix length, rail
code count, and flatline state. Existing pulse and respiratory gates
share the same complete/non-rail predicate with no change to the
estimator formulas. The historical feature provider now refuses to
classify failed morphology, rail ADC codes, flatline, or incomplete
waveforms as clean 25 Hz coverage. Optical artifact diagnostics retain
rail/delta ambiguity, flatline, and missing morphology distinctions.
Native PIP shows qualified status separately from reconstructed codes;
the burst word is no longer labelled a per-record sequence.

Python preserves all 24 signed deltas and anchor bits, exposing full
approximate codes only for diagnostics; existing samples view still
ends before the first ambiguous delta. No destructive archive change.
16 Swift isolated assertions and four Python unittest cases on reduced
logic harnesses passed, including both rail endpoints and the existing
repository captured R26 fixture (25 codes, terminal 364799). New native
provider and decoder regressions await current-head CI. The inspected
160 KB prefix of an older shared archive yielded 264 CRC-valid frames,
170 R18, no R26; therefore it does not independently validate the
new R26 findings against that archive. No full archive replay or
physical calibration claim is made.

## Python / Windows format-2 transport parity

The native AA02 quarantine is mirrored in the Python streaming
reassembler. Only complete inbound envelopes with valid bounded length,
header CRC and payload CRC establish an opaque boundary. Never emit
their body or scan embedded AA01-looking records as independent frames.
Retain existing dropped/bad counters and separate quarantine counts.
Corrupt candidates still use the prior resynchronization path; unknown
formats and the outbound marker remain unsupported. This is containment,
not support for the opaque message's semantics.

The live Windows route passes its existing monotonic elapsed time to
expire a recognized stalled AA02 prefix after 12 seconds. Offline replay
without timestamps remains deterministic and retains incomplete tails
as pending. Windows and chunk replay diagnostics expose separate
quarantined frame/byte counters; Windows also reports partial timeouts.
Legacy explicit JSONL frame rows retain their existing audit treatment;
this is not a re-verification of those rows.

Ten focused hardware-free Python tests passed against repository
framing, checksum and GATT sources, whose baseline Git blob hashes
were verified locally. Coverage includes all fragmentation boundaries,
bytewise and consecutive envelopes, corrupt CRCs, incompatible formats,
invalid and maximum length, explicit timeout, deterministic offline
pending tails, and unchanged Gen4/AA01 behavior. Windows and capture
audit integration regression cases are added for full CI.

## CI compatibility repair: gyro rail counter

The first complete six-platform Python matrix on 70954927 reported a
failure in test_positive_rail_not_counted. Ubuntu 3.11 and Windows 3.11
logs both show exactly one unexpected failure among 1129 tests (two skips,
six expected failures). The old gyro_rail_samples API reports only the
negative startup rail. Preserve that contract, expose gyro_any_rail_samples
as the union of both signed endpoints, and expose both positive/negative
counts. The raw decoder's gyro_rail_sample_count still counts both rails.
The live Windows aggregate now publishes legacy negative, positive and
any-endpoint counts separately. Regression assertions preserve the original
negative-only behavior and cover a mixed-endpoint vector without double
counting. No scale or physiological formula change. New head CI required.
