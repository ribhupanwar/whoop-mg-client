# V18 strap-fit producer and archive diagnostic cross-check (2026-12-13)

Reference image: expanded 50.41.1.0 firmware, SHA-256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
Addresses below are file offsets; static mapped address = file offset + 0x49000.
Cross-version physical equivalence is not established.

## Strap-fit producer, separate from sleep flag

Complete decompilation of 0x661dc and direct Thumb instructions at
0x58c80..0x58c86, 0x58cfc..0x58d0c and 0x4f3f8..0x4f420 establish
the following producer-to-wire path. Function 0x661dc returns a byte to
the parent (r6); parent stores it to output+0x209. If that value equals 2,
the parent ORs 0x800 into output+4. The V18 writer shifts output+0x209
by two and masks with 0x0c before writing frame[0x51] = inner[73].
The status word output+4 is serialized at inner[24:28], so bit 11 is
inner[25] & 8. The referenced log string at file 0x108c2a begins
"STRAP_FIT_DETECTOR V%d: Motion = %u, Motion Fundamental = %.2f, CurrentState = %u, SmoothedState = %u, Confidence = %.2f".
Its absolute pointer is present in the function literal pool, 0x66774
= 0x151c2a. Thus this is strap-fit classification, not REM/deep/light
sleep staging, nor a respiratory-rate field.

The recovered function includes a gated spectral feature classifier,
three 1024-position power arrays, 18 normalized features and a rolling
60-element class-code count. Literal words at 0x66550, 0x66554,
0x66568 and 0x66590 are float32 42, 90, 0.01220703125 and about 0.55.
The vote denominator and threshold literals at 0x66764/0x66768 are 60
and approximately 0.4. These are internal parameters; input cadence,
units, all code labels and performance against fit ground truth are
not verified. Do not convert them into a health score or change the
existing algorithms. The OR instruction is directional, not proof
that every occurrence of bit11 must originate from fit code 2.

The earlier cardiac producer linkage is also retained: 0x636ec writes
its accumulated raw flags to param_12, passed as local_38 by 0x60314,
which stores it to +0xa3c; 0x58690 copies +0xa3c into output+4.
The wire word is established, but not every bit meaning. In particular
the internal 0x10000000 flag requires both input bytes +0x23e/+0x23f
nonzero; other raw mask conditions must not be named without upstream
semantic evidence.

## Independent raw capture reassembly

Archive STRAP-diagnostics-95D19041-FE64-4838-A013-E7A20E3F29CF.zip.
Only FD4B0005 raw chunk lines, not duplicated parsed frame summaries,
were reassembled with independent format-1 header CRC16 and payload
CRC32 checks. Each selected member window was at most 12000 bytes;
potential partial first/last JSONL lines were discarded. The following
are nonexhaustive samples, not a full archive census.

| Member timestamp | Windows / offsets (bytes) | CRC-valid frames | Unique V18 within sample |
|---|---|---:|---:|
| 20261117-073348 | 0,400000,1000000,2000000,4000000,6000000,8000000,10000000,12000000,14000000,16000000 | 196 | 159 |
| 20261202-064024 and 20261202-064236 | each 0,500000,1500000,3000000,5000000,7000000 | 213 combined | 171 combined |

The attempted 18000000 offset of the November member returned a bridge
error and is excluded. No CRC rejects, skipped reassembly bytes or
trailing wire bytes in the 23 readable windows. Unique counts use
record index, epoch and fractional timestamp within each sample;
no conflicting bytes at those identities. These are not cross-device
deduplication keys. Across the two date samples, all 330 records match
the sleep-state and contact-bit relationships. All had strap-fit code
0 and no status bit11, so the nonzero fit states remain physically
unvalidated. December sample sleep codes: 146 with raw code 2, 25
with raw code 3. Its explicit zero-fill comparison had 0 conflicts.
Its oxygen byte histogram: 158 zero, 3 code 0x80, 10 code 0xa0.
The November sample had all 159 oxygen bytes zero. The 13 nonzero
codes are consistent with the reference writer's diagnostic mask
0xbc, not percentage readings. No 98 code or independently validated
numeric oxygen value was observed in these samples.

Separate small December 12 raw logs 001347, 001604 and 003157
also yielded 185 CRC-valid FD4B0005 frames, 44 V18 occurrences
(15/15/14; overlapping captures), all matching state/contact
and all fit code zero. Do not add overlapping occurrences to the
330-record unique sample count.

## Native integration and verification

Added optional StrapFitEvidence to V18FirmwareReferenceEvidence,
which is already called by RawPipelineDiagnostics on sampled actual
native historical packets. It counts the four raw fit codes and
the one-way code-2/bit11 relation, including contradictions, without
gating accepted packets. Separate denominator for old diagnostic
exports. The existing V18Decoder.strapFitStateRaw extraction is correct
and unchanged. Added a native XCTest for all four raw values,
contradictory bit11 patterns, decoder parity and legacy Codable.
No production physiological scoring, raw storage, ACK policy, BLE
acceptance or Golden UI change.

Standalone Linux Swift 6.2.1 harness compiled the exact source and
passed the existing 13-record diagnostic/zero-fill assertions,
new five synthetic fit cases, legacy export/denominator assertions
and replay of the 171-record December oxygen-code histogram as
constructed diagnostic-only frames. This last check preserves
aggregate counts, not a full native replay of the original records.
Source blob e2fa2239522fd9e2f8c1e7dac9ec9ea762e5ee6a matches the
compiled source. Native iOS CI and physical nonzero fit states are
still pending. The full fixed-commit census remains running on
the earlier archive (job b8803f09ad5d4188aba63e4cf0cfce91);
do not substitute that job for new-reference full-archive testing.
The bridge's arbitrary/new Python test execution is disabled.
No private fixture, raw health record, or per-record identifier
was committed or exported.

## Additional sensor status-word validation

Reference writer function file 0x58038 and parent instructions
0x59fb0..0x59fcc produce three halfwords, output+0x202/204/206,
serialized at V18 inner 67..72. The low two bits identify group 0/1/2.
For group 2, a separate byte condition may additionally set 0x04.
Disabled path at 0x580a0 ORs the prefix with 0x0c00.
The enabled path packs independent two-bit fields at bits 4..5 and
6..7, a four-bit field at 8..11, and upper flags from input
+0x21c..0x21f at shifts 12,14,13,15 respectively, truncated to u16.
No new LED current scale, wavelength, physiological saturation label,
or physical disabled-state inference is established.

Independently reassembled FD4B0005 raw chunk lines and validated both CRCs:
* Complete post-firmware-research.log, 50.44.1.0: 124 valid frames,
  46 V18 occurrences, zero CRC failures, skipped or trailing bytes.
* Eight 12000-byte windows of archive capture-20261117-073348,
  offsets 0,400000,1000000,2000000,4000000,6000000,8000000,10000000:
  144 valid frames, 109 unique V18 records within the sample, zero
  identity conflicts, CRC failures, skipped or trailing bytes.
  These windows overlap the earlier documented sample; do not add
  them to its unique-record census. Partial edge JSONL lines excluded.
  Historical capture firmware is not independently established.

Across these 46+109 observations all three low-two-bit selectors and
reference low-nibble prefixes match. Group0 raw words: 0x0b50 (139),
0x0960 (14), 0x4960 (1), 0x5960 (1). Group1 0x0c01 (155) and
group2 0x0c06 (155). Both latter groups have the disabled-path
pattern, not proof that physical optical hardware was disabled.
Group0 upper nibble is nonzero in two observations. All 155 have
oxygen code 0, fit code 0 and second status-word bit7 clear.

The routine file 0x64514 loads a float from RAM 0x100ae914, returns
zero when nonpositive, otherwise clamps 30..210 (upper literal
0x6456c = 0x43520000), adds 0.5 and converts to an unsigned byte.
At 0x58c14..0x58c22, one conditional path shifts this byte into
output+8 bits8..15 and ORs bit7. The other path at 0x58d10..0x58d36
can set bit7 independently and packs other internal bytes. Therefore
the presence of bit7 alone is not a validated alternate-HR validity
gate, and byte29 is not established as respiratory rate. No nonzero
bit7 observations in these samples; further source tracing needed.

Native V18FirmwareReferenceEvidence.SensorWordEvidence is wired
through its existing observed historical packet route; own optional
denominator for older exports. Bounded histograms retain separate
raw bit slices, count selector/prefix mismatches and disabled-path
patterns separately from upper flags. No decoder acceptance,
calibration, production metrics, storage, UI or BLE changes.
Standalone Linux Swift compiled the exact source blob
66b0ca05bdcaf7f131508fff559b6f033ff694b5; aggregate histogram regression
on 155 constructed diagnostic frames, mismatch and wrong-layout
checks, Codable round trip and legacy-denominator assertions passed.
The aggregate histogram regression is not a native replay of the
original raw frames. Added native parsed-inner XCTest; full iOS CI
remains pending. No private fixture or raw record was committed.
