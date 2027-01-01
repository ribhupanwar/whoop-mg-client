# V18 serializer and SpO2 producer linkage, 2026-12-13

Scope: pinned expanded firmware 50.41.1.0 SHA-256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
Addresses are file offsets; static mapped address = offset + 0x49000.
The raw probe report firmware-sensor-reference-probe-20261213-210515-668416.log
contains all six coefficient rows, 15 immediate memory candidates, 3 literal
load candidates and 2 aligned pointer words, with no candidate-list truncation.
The private sequence-native fixture was not accessed or transferred.

## Exact optical coefficient table

The completed raw probe supplies all 24 binary32 words at file
0x10b330..0x10b38f. Group 1 is
375a1a93, 38f59395, 3827c5ac, 3f800000.
Groups 0,2,3,4,5 are all
37d1b717, 3875c945, 38bcbe62, 3f800000.
The noise-model table index is not an independently established wavelength.
tools/firmware_psnr_math.py now accepts all six exact rows for its
double-precision reference only, not a binary32-equivalent production estimator.

## V18 frame writer identified

Candidate file 0x4f44c led to the function prologue at 0x4f294
(static 0x98294). The base-zero Ghidra function query still returns
not_found, but bounded Thumb instruction reads directly establish
the following stores. The function writes AA 01 at frame[0:2],
length 0x74 at frame[2], type argument at frame[8], revision 0x12
at frame[9], sequence word at frame[11:15], epoch word at
frame[15:19] and fractional halfword at frame[19:21].
All listed inner offsets below subtract the eight-byte frame prefix.

| Internal source | Inner destination | Instruction evidence |
|---|---|---|
| output+4, uint32 | 24..27 | 0x4f310/0x4f312 |
| output+8, uint32 | 28..31 | 0x4f314/0x4f316 |
| output+0, byte | 32 | 0x4f318/0x4f31a |
| output+0x18, word | 33..36 | 0x4f31e/0x4f320 |
| output+0x1c, word | 37..40 | 0x4f324/0x4f326 |
| output+0x20, word | 41..44 | 0x4f32a/0x4f32c |
| output+0x24, word | 45..48 | 0x4f330/0x4f332 |
| alternate counter source path | 49..50,53..54,56 | 0x4f33e..0x4f36a,0x4f48a..0x4f49e |
| output+0x202/204/206 | 67..72 | 0x4f3e0..0x4f3f4 |
| output+0x208/209/20a/20b | 73 packed | 0x4f3f8..0x4f420 |
| output+0x20e | 74 | 0x4f424/0x4f428 |
| output+0x448 | 97 | 0x4f44c/0x4f450 |
| output+0x44c/44b | 98/99 | 0x4f458/0x4f45e/0x4f460 (REV16) |
| output+0x44a/449 | 100/101 | 0x4f454/0x4f45c/0x4f464 (REV16) |
| output+0x21c | 105..108 | 0x4f336/0x4f33a |

The producer already links output+0x449/44a to the pSNR A/B log
arguments at file 0x5a16c..0x5a19a, literal string file 0xd5c9e,
with unavailable 0x80 stores at 0x5a3ca/0x5a3ce.
REV16 confirms wire B then A, matching the current STRAP decoder.
The adjacent values come from 0x6979c, two numeric inputs from the
same table used by 0x69830, quantized by multiply 0.03125 then
unsigned quantizer shift 8 (effective factor eight). This is not
an independently calibrated photodiode unit or wavelength.
Output+0x448 comes from the unsigned input word output+0x300 via
0x5fb24, which clamps above 254 to 255. Do not call this a percentage.

The SLEEPFLAG routine 0x66bbc updates bits 29..30 of output+4.
The normal extraction path at 0x58bcc..0x58be4 maps these to
output+0x20a, and the writer shifts that field by four and masks
0x30. A separate firmware override path exists, so mismatched
inner[27] bits5..6 and inner[73] bits4..5 are evidence, not
grounds for dropping a record. Bits 2..3 and 6..7 remain separate
classifier/flag fields; no REM/deep/light stage mapping is proven.
Byte 35 is inside the word inner[33:37], independently corroborating
the existing prohibition on reading it as a respiratory rate.

## SpO2 linkage and fallback

The producer at file 0x58b22 calls 0x605c0 and writes its return
byte to output+0x20e at 0x58ba0. The corresponding diagnostic
literal at file 0xd5779 contains "SIGPROC: cnt %u, SPO2 runtime: %.2f ms".
The V18 serializer stores that exact byte at inner[74].
This establishes the pinned-firmware producer identity, not medical
accuracy. The calculation uses optical peak-derived values and
DC-like averages, with a ratio-of-ratios. Exact channel wavelengths,
signal timing and validity input meanings are not all established.

Literal pool 0x60894 is 4197322d (18.899499893188477);
0x60898 is 42dd4a09 (110.64459991455078).
Instructions 0x6082c..0x6083e calculate intercept minus slope
times the internal ratio, then rounding and unsigned quantization.
The output branch maps below 70 to code 1, 101..103 to code 2,
and >=104 to code 3. At 0x60814..0x6082a either of two DC-like
averages being zero branches to 0x6085a, returning 98 (0x62)
before the final flag override. Thus an otherwise unflagged 98
can be a numeric estimate OR a fallback. This cannot be separated
from inner[74] alone. Preserve both possibilities. Do not reject all
98 values or represent them as independently valid.
The routine ORs diagnostic bits 0x04/08/10/20/80 at 0x60796..0x607b6.
In particular 0x80 is a diagnostic flag from a peak processing
branch, not independently proven optical saturation. Keep raw
flags separate from estimates. The current general decoder already
withholds non-70..100 codes from percentage estimates; no new
production score or display logic is changed here.

## Physical cross-check and implementation

Independently reassembled the shared post-firmware-research.log
FD4B0005 chunks (50.44.1.0) with header CRC16 and payload CRC32:
124 valid frames, zero rejects, zero skipped/trailing bytes.
All 46 exact-length V18 records matched the raw sleep-state mirror
and contact-bit relation. Inner[56] was 0x10 for all 46,
inner[97] was zero, inner[74] was zero. pSNR B was 34..36 and A 32..35.
This is a consistency check on a different firmware, not proof of
same-version semantic equivalence, oxygen calibration, or freshness.

Added tools/firmware_v18_wire_evidence.py: exact opt-in historical
inner layout, two raw uint32 status words, raw state/motion/counter
and optical fields, independent mirror checks, signed pSNR unavailable
views, and version-specific SpO2 fallback/diagnostic-code view.
It also provides unrounded double-precision calibration arithmetic
only on an already established internal ratio; no raw optical data
is converted into a health estimate. All raw bytes retained.
The six-row pSNR reference and new V18 evidence module passed
11/11 isolated synthetic tests, with repository source/test blobs
matched to the tested copies. Full repository/native CI, matching
physical reference-version validation, complete serializer function
decompilation, other status-bit semantics and respiratory source
tracing remain outstanding. Existing production algorithms, decoded
values, firmware acceptance, BLE and UI are unchanged.

## Cardiac candidate slots, independent of respiration (follow-up)

Pinned file-offset decompilations 0x636ec, 0x60314, 0x58690 and
direct serializer instructions 0x4f2f8..0x4f316 establish a chain.
0x636ec writes output parameter 18 as rounded intermediate param_10
before later branches can update param_10; 0x60314 returns the final
rounded param_10 as the primary HR byte. Parameter 19 is a separately
rounded candidate multiplied by the binary32 literal at 0x63e68
(0x42700000 = 60.0); parameter 20 is a second candidate with the
same factor, written when the candidate count exceeds one. Parameter
21 is set when an internal float equals either of two reference
values. The first three outputs are stored at +0xb4c/d/e; the fourth
at +0xb4f. The normal 0x58690 path at 0x58d10..0x58d36 packs these
as inner[29], [30], [31] and a conditional inner[28] bit 7. The other
path at 0x58c14..0x58c22 uses 0x64514 (positive clamp 30..210, round,
otherwise zero) for byte 29 and also sets bit 7. Consequently bit 7
when set does not disambiguate these paths. Do not infer that byte
29 equals the final primary HR, that bytes 30/31 are a packed RR
interval, or that either slot is a validated respiratory rate.
Exact candidate-source semantics and runtime mapping are not proven.

Independent FD4B0005 reassembly, CRC16 and CRC32:
* Complete post-firmware-research.log, 50.44.1.0: 124 valid frames,
  46 unique exact V18, all bit7 clear, byte29 92..104, both candidate
  slots zero. Zero CRC rejects, skipped or trailing bytes.
* Archive 95D19041 capture-20261117-073348, eight 12000-byte windows
  at offsets 0,400000,1000000,2000000,4000000,6000000,8000000,10000000:
  144 valid frames, 109 unique exact V18, no CRC rejects, skipped,
  trailing or conflicting identities. All bit7 clear, byte29
  77..93, both slots zero. Primary-minus-byte29 distribution:
  0:73, +1:5, -1:16, -2:10, -3:5. These overlap previous samples;
  do not add to a unique full-corpus census. Archive firmware unknown.

Native diagnostics now retain separate bit7 groups, nonzero primary
and candidate comparisons, and independent slot nonzero counts with
an optional denominator for old exports. Existing V18 auxiliary
bytes remain unchanged and separately accessible. The legacy packed
raw view remains for compatibility, not an RR measurement. A Linux
Swift 6.2.1 standalone harness of the new counter type passed the
109-case aggregate reconstruction (synthetic frames matching the
observed distribution), bit7-set, zero HR, slot, bounds and Codable
checks. It is not full native replay or iOS CI. No nonzero slot or
bit7-set physical observation in these samples; no changes to
physiology, storage, packet acceptance, UI, or firmware security.
