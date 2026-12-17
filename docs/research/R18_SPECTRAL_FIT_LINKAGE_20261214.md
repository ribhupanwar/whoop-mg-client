# R18 spectral-source and strap-fit classifier linkage, 2026-12-14

## Scope

Pinned expanded 50.41.1.0 SHA-256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
All executable addresses below are base-zero file offsets. The literal
pointer values are static evidence, not a live memory trace. No installed
50.44.1.0 equivalence, physical sensor identity or manufacturer authenticity
is established. No device settings were changed.

## Shared input context independently established

At 0x5889c, the PC-relative literal at 0x589fc contains little-endian
88 b4 09 10 (0x1009b488). 0x5889e calls 0x60314 with this input.
The three spans independently verified at 0x630a2, 0x630ce and
0x630f4..0x63100 therefore begin at static pointer values 0x1009c2a0,
0x1009c430 and 0x1009c5c0 (context offsets +0xe18, +0xfa8, +0x1138).
Each is a 100-position stream passed through preprocessing and reduced
to 25 positions. A fourth 100-position stream at +0x12c8 (0x1009c750)
enters a different path at 0x6311e..0x6315c including an absolute-value
loop. Do not equate the three streams with physical X/Y/Z without tracing
their actual acquisition writer.

At 0x58c84, another literal at 0x58d48 contains exactly the same four
bytes 88 b4 09 10. 0x58c86 calls 0x661dc. Its 0x661fc call to
0x660d4 passes that input context. Direct Thumb checks at
0x66116..0x66138 independently confirm the same three spans with
decimation by 4; 0x660fa..0x6610c copy two additional 25-position
spans at +0x1b0 and +0xa38. A five-iteration loop at
0x6614a..0x6616c processes these five streams. This closes shared
static input identity between the spectral-source and the second
classifier, not physical sensor identity.

## Second classifier and exact R18 output

At 0x58c80 the caller reads output+0x448, the same byte location
subsequently clamped at 0x5a1a4..0x5a1ae and serialized to inner 97.
0x661ea saves r2 (not the byte argument), while the caller puts the
byte in r1 at 0x58c80. 0x661ec invokes 0x66018 on r1. That helper
updates a five-position history and a 15-position flag history.
The r2 input is saved in r4 and independently checked at 0x66226.
Do not mistake this independent gate for a direct byte-97-zero gate.
The float comparison constants at 0x66550 and 0x66554 are 42.0 and
90.0. The helper's input/history statistic and the constants alone
do not qualify an HR or cadence interpretation.

0x6624a..0x66276 executes three 250-input/1024-size transforms.
The decompilation shows spectral energy and harmonic ratios,
18 normalized features, and a model evaluator at 0x667e0; direct
Thumb shows table-driven feature comparisons in that evaluator.
0x66780 initializes a model descriptor with 18 and 18 in its first
word and populates 50 pointer pairs (0x667ac..0x667c0). This is
structural evidence, not verified model labels or a complete replica.
The output history at 0x6662e..0x6664c contains 60 entries, counted
into four numeric bins. At 0x6667c..0x666a2 the maximum bin is selected;
the literal 0x66764 is 60.0 and 0x66768 is float32 0.4. If the
winning count / 60 is <= 0.4, the output becomes raw code 1.

At 0x58d02 the classifier return byte is stored at output+0x209.
0x58cfc..0x58d0c additionally ORs 0x800 into output+4 if the
returned class is 2. 0x4f408..0x4f420 packs output+0x209 into
complete-frame byte 81 bits 2..3, i.e. R18 inner[73] bits 2..3.
0x4f310..0x4f312 copies output+4 to complete-frame bytes 32..35,
therefore the 0x800 OR-write corresponds to inner[25] bit 3.
The existing STRAP V18Sample.strap_fit_state_raw property already
exposes the same two-bit value. No new semantic class labels or
sports classification are established. Other writers can set or
clear bits; this OR-write is not a universal equality rule.
The classifier call precedes the final byte-97 clamp in the inspected
caller path; do not assume the observed input is the same record's
final byte 97 or use same-frame correlation to assert causation.

## Retained-data check

Full independent Format-1 CRC16/CRC32 replay of fd4b0005 raw chunks
in r22-activation-20261214-010317_20261214_012227.log (159501 log
bytes; marker 50.44.1.0): 208 valid frames, 54 R18 occurrences,
27 distinct exact R18 payloads, zero CRC errors, zero dropped or
trailing bytes. All 54 R18 occurrences have raw fit state 0 and
inner[25] bit 3 clear; 36 have byte 97 zero and 18 nonzero.
After exact payload deduplication the counts are 18 and 9.
No historical/live R21 or R28 candidate occurred in that route.
This cohort does not exercise fit state 2 and cannot validate its
OR-write physically.

A separate 96000-byte prefix of firmware-imu-research.log
(573199 total log bytes, marker 50.44.1.0) contains 15 CRC-valid
live R21 frames and no R18 on the inspected fd4b0005 route.
No same-acquisition R18/R21 pairing is possible from these two
inspected scopes; no axis or scale correlation is claimed.

## Integration

The existing ZIP relationship audit now records raw fit state,
state/byte-25-bit-3 and state/byte-97 cross-counts and explicit
counterexamples. It also inventories CRC-valid revision-28 candidate
occurrences and aligned inner lengths on history/live data routes
separately, without treating command or event sequence bytes as
sensor revisions. Neither spectrum body length nor serializer is
qualified. Exact source/test blobs independently exercised with
three local Python tests, including all 2048 combinations of four
fit states, 256 byte-97 values and two bit-3 values:
78f8ddce89f9b31f419c1d114d241796698ef3f8 and
55481e36b42998f330c70de7972f6400785073b9.
An additional archive/CRC integration regression is included; full
repository/native CI has not been run locally. No private raw captures,
firmware binary, decoder acceptance, physiological algorithms,
history storage or firmware security gates changed.

## Exact internal conversion follow-up

Direct Thumb 0x6601e..0x66030 converts the integer passed in r0 to
float32. At 0x66038..0x66046 the literal 0x660c0 (bytes 00 80 3b 3f,
float32 0.732421875) multiplies that value before passing it into
the five-position shift helper 0x5fd5e. Its 0x5fd82..0x5fd8e shifts
the existing values and writes the new one at index 0.
0x6604a..0x66058 invokes 0x5fc0c, whose decompilation and direct
Thumb 0x5fc28..0x5fc46 confirm it excludes zeros before finding a
median. The empty-result literal at 0x5fd08 is zero; the even
nonzero-count path averages the central two values. The result
is stored at the classifier context +0x24 and compared with the
strict 42.0 < value < 90.0 range at 0x66206..0x66222.
This is the first independently confirmed downstream numeric
conversion of the output+0x448 code. It is an internal reference
quantity, not proof of BPM, SPM, Hz or instantaneous R18 validity.
A separate 15-entry flag history is reduced at 0x66072..0x6608a;
the count must exceed 11. In the mode-1 branch a separate incoming
float is compared to 0.45 (literal 0x660c4); otherwise the history
statistic is checked against the 42..90 range. The later r2
zero gate remains independent of the byte argument in r1.
No numerical conversion is promoted to the production decoder.


## Follow-up correction: real versus complex transform length

See [R18 spectral grid and gait separation](R18_SPECTRAL_GRID_20261214.md).
Direct initializer evidence at 0xa52d6..0xa52de and 0xa4bc4..0xa4bc8
proves that 0x400 describes the 1024-point complex transform, while
0x800 describes the 2048-point real input transform. The earlier
shorthand “1024 FFT” did not specify that distinction. The nominal
25 Hz real-input grid is 25/2048 Hz per bin and matches the exact
reference conversion literal 0.732421875 cycles/minute per bin.
Physical cadence and installed-firmware equivalence remain unqualified.
