# Firmware-corroborated R22 tag 6 and tag 9 layout evidence

Scope: pinned WHOOP firmware 50.41.1.0 expanded SHA-256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
All addresses below are file offsets; static mapped address = offset + 0x49000.
The current physical band uses firmware 50.44.1.0. No matching local physical R22
packet was captured in the inspected windows, and cross-version equivalence,
manufacturer authenticity and installation authorization are not established.

## Tag 6 writer

Complete decompilation at file 0x68a74 (static 0xb1a74), independently checked
against Thumb instructions. Caller file 0x5a3de invokes it with output body
pointer in r2; file 0x5a1d6 sets r2 to output structure + 0x314.
The writer sets body[0]=6 and body[1]=0 at 0x68a8c/0x68a8e.
The loop processes 25 samples and writes three signed int16 arrays at body
offsets 5, 55, 105. Its source advances 8 bytes per sample, with the three
axis sources 200 bytes apart. This corroborates the existing 25-sample
array layout; neither sample rate nor g/LSB calibration is established by
these instructions alone. Do not change the existing scale.

| Body offset | Inner offset | Width | Evidence |
|---|---|---|---|
| 0,1 | 13,14 | u8 each | tag 6 / subversion 0 |
| 2 | 15 | u16 LE | input + 0x1a12; load/store 0x68b54/0x68b58 |
| 4 | 17 | u8 | input + 0x1a15; 0x68b62/0x68b66 |
| 5,55,105 | 18,68,118 | 25 i16 LE per axis | three arrays; 25-iteration loop |
| 155..157 | 168..170 | u8 each | sign-product activity counters; stores 0x68b42/48/50 |
| 158 | 171 | u8 | input + 0x1a16; 0x68b5a/5e |
| 159 | 172 | u16 LE | zero-extended input byte + 0x1a14; 0x68b68/6c |
| 161..162 | 174..175 | two opaque bytes | not written by this routine |

Counters use sign bits of products of successive centered values; the
routine uses an existing output-buffer sum and unsigned division. Do not
reinterpret the raw counters as steps, directly comparable calibrated motion,
or an independently validated zero-crossing estimator. The suffix high-byte
zero observation is diagnostic only; a future nonzero value remains intact
and is not rejected. No implied padding or freshness in the opaque tail.

Implemented additive raw-field views on existing Python V22ResearchRecord
and Swift Gen5V22Record. Legacy axes and scaling, accepted packet families,
storage, algorithms, and feature-provider behavior are unchanged.
Synthetic repository tests cover every raw offset, signed rails, metadata,
nonzero opaque bytes, high-byte contradiction and unknown tag/subversion/length.
Isolated Python property tests (3) and Swift property compile/assertion harness
passed using the new property logic with a minimal record wrapper. These are
not the full repository suite or an iOS build.

## Tag 9 writer

File 0x68b78 (static 0xb1b78) writes tag 9 / subversion 0, one 32-bit
anchor at body+10 and 49 signed 16-bit differences starting at body+14.
Thumb at 0x68bbc..0x68bd6 confirms subtraction and clipping to int16
rails [-32768,32767], with lower bound literal 0xffff8000 at 0x68be8.
Body 2,6,8,112,116,118,119,120 are written at their existing widths;
body119 is set to zero by this routine and body120 carries the numeric
channel argument. The parent at file 0x68bec uses channels 0..5.
The unwritten body tail is not assumed to be zero or fresh. Existing queued
optical code already preserves these widths, reconstructs modulo 2^32 and
marks the first rail and following samples ambiguous. No new optical
channel/wavelength mapping or production acceptance rule is needed.

## Signal-quality producer lead

File 0x5a104 and 0x5a112 write signed-byte values at signal-output structure
+0x449/+0x44a. File 0x5a3c8..0x5a3ce writes 0x80 to both in the alternate
path. File 0x5a172..0x5a176 and 0x5a16c..0x5a170 load these values as signed
bytes for the first and second numerical arguments of the log at file
0xd5c9e: SIGPROC pSNR A/B and hr_switching_state. The log and its argument
order establish internal A/B semantics and unavailable byte, but the final
V18 wire stores from these structure offsets still need tracing. Current
V18 readers already preserve signed views at inner[100:102] and exclude
-128 in their available views. Do not change their mapping, weighting or
physiological score logic without the serializer and matching physical evidence.

Further work: trace the complete output structure consumers in the rebased
project, then verify packet wrapper and actual captures. No calibrated SpO2,
respiration, sleep-stage or motion estimate is newly claimed.

## Follow-up: tag 3 candidate sample-count discrepancy

Complete decompilation of file 0x688dc (static mapped address 0xb18dc)
sets tag 3/subversion 0, writes anchors at body +2 and +0x36, and uses two
23-iteration signed-difference loops. Independent Thumb checks:

- 0x68920..0x68946: subtract adjacent selected signed 32-bit inputs,
  clamp, store a halfword at body +6 + 2*i; compare loop counter with
  0x17 (23), advance source by eight bytes.
- 0x68950..0x68976: same 23-iteration pattern, second array at body +0x3a.
- 0x68978..0x68992: copy five 32-bit words at body +0x6a,
  +0x6e, +0x72, +0x76, +0x7a.
- 0x68996..0x689ba: copy three 16-bit metadata words at body +0x7e,
  +0x80, +0x82 and two bytes at +0x84/+0x85.

The existing reference-based tag-3 decoder uses 24 deltas per anchor.
For this writer's layout the 24th read would consume body +52/+104
(inner +65/+117), neither written by the inspected routine. Those two
halfwords must remain independent raw evidence, not presumed zero,
fresh or valid samples. A rail in such a word would otherwise appear as
an ambiguous final delta. The writer may use a preexisting buffer;
we have not demonstrated the outer record dispatch or equivalence across
firmware 50.41.1.0 and the physical band's 50.44.1.0.

| Candidate field | Inner offsets | Width |
| --- | --- | --- |
| Window A anchor | 15..18 | i32 LE |
| Window A deltas | 19..64 | 23 i16 LE |
| Unwritten word A | 65..66 | u16 LE, raw |
| Window B anchor | 67..70 | i32 LE |
| Window B deltas | 71..116 | 23 i16 LE |
| Unwritten word B | 117..118 | u16 LE, raw |
| Signal words | 119..138 | 5 u32 LE, raw |
| Metadata words | 139..144 | 3 u16 LE, raw |
| Flags | 145..146 | 2 u8, raw |
| Unwritten tail | 147..175 | 29 opaque bytes |

Implementation: add an independent firmware-layout candidate to Python
and Swift record readers. Existing tagged_fields / taggedFields stays
unchanged, including all legacy consumer behavior. Attributed archive-copy
coverage now counts writer-candidate frames/samples and nonzero/rail-valued
unwritten words separately; the legacy ambiguous-window statistic retains
its original meaning. No changes to score recipes, wire acceptance or raw
storage. The candidate is not a version-negotiated production decoder.

Validation: all three new Python synthetic tests ran successfully in an
isolated wrapper containing the new property and coverage logic; the
test file blob hash was independently matched to the pushed repository
(320abc9d7187a03981b01ce6f2844a5d70718c7b). An isolated Swift compile and
15 assertions also passed. Neither constitutes a complete repository
test run or native iOS build. Full CI and matching-version physical
validation are pending.
