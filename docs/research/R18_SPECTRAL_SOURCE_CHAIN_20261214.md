# R18 byte 97 spectral-source chain; R28 linkage unproven

2026-12-14. Read-only Ghidra/Thumb evidence in pinned expanded
50.41.1.0 image SHA256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
All listed instruction addresses are base-zero file offsets. Runtime
mapping, manufacturer authenticity and equivalence to connected
50.44.1.0 hardware are not established here.

## Verified upstream chain

- 0x6037e calls 0x62eac; 0x630a2, 0x630ce, 0x630f4..0x63100
  pass three separate input spans at +0xe18, +0xfa8, +0x1138 through
  100-position preprocessing. At 0x630c4, 0x630ec and 0x6311a,
  0x5faf0 selects every fourth position into three 25-position
  outputs +0x6a4, +0x708 and +0x76c. Physical axis identity is not
  established by those offsets alone.
- 0x603a0 invokes 0x63324. Its calls at 0x6339c, 0x633aa, 0x633b8
  consume those three outputs through 0x62818 (which calls the
  250-input, 1024-FFT processing helper 0x65404). 0x633ce then
  tail-calls 0x628e0, passing the earlier reference-spectrum context
  and the three additional spectral contexts.
- 0x62916 calls 0x6b074. 0x6b0c4..0x6b11e selects three unsigned
  candidate indices conditionally. 0x6b19e, 0x6b1b2 and 0x6b1ce
  call 0x69ab0 for pair comparisons. 0x69ab0 compares positive
  indices and returns their mean on its agreement path.
  0x6b20a..0x6b216 combines three candidates on another path.
  0x6b21a..0x6b26a retains short candidate histories. Additional
  harmonic comparisons and state branches occur later. The constant
  at 0x6b41c is 0x3f3b8000 (0.732421875) used in spectral comparisons;
  this alone does not qualify a physical conversion of byte 97.
- The 184-byte internal result begins at SP+0x280 in 0x6b074.
  0x6b58c..0x6b5aa adds 0.5 to s17 and s18 and converts to u32.
  0x6b5ae stores these words at SP+0x320 and +0x324, i.e. result
  offsets +0xa0 and +0xa4. 0x6b5bc..0x6b5c0 copies all 184 bytes.
  The null-input branch at 0x6ccc4..0x6ccd0 writes zero words.
- 0x62920 copies the result into the pointer passed through
  0x63324. 0x6054c contains 0x100abf18; thus result word +0xa4
  is 0x100abfbc. 0x60474..0x6047e copies this 184-byte result
  into the intermediate output at +0xa48.
  The intervening memory link is now independently closed by the
  literal loads: 0x5889a loads r1 from 0x58a18 (little-endian bytes
  20 a9 09 10 = 0x1009a920) immediately before calling 0x60314
  at 0x5889e. That is the output base passed to 0x60314. Its
  destination at +0xa48 is exactly 0x1009b368. The source literal
  at 0x6054c is 18 bf 0a 10 = 0x100abf18. At 0x589f0, the
  source literal at 0x58a3c is 68 b3 09 10 = 0x1009b368; the
  subsequent 184-byte copy writes to output+0x25c. Thus the
  original result's word +0xa4 becomes output+0x300 exactly.
  These are static pointer identities in this reference image,
  not an independent live memory trace or physical calibration.
- The directly verified terminal path is 0x5a1a4 load u32 from
  output+0x300, 0x5a1a8 call 0x5fb24, 0x5a1ae store to +0x448,
  0x4f44c..0x4f450 serialize to complete-frame offset 105,
  equivalent to R18 inner byte 97. 0x5fb24..0x5fb2c clamps any
  unsigned word >=255 to 255. This proves 0..254 preserve the
  pre-clamp integer and 255 represents any pre-clamp word >=255
  for the reference writer. It does not prove a validity sentinel.

The separate 780-byte feature structure populated by 0x6db34 and
0x6dd0c, consumed by 0x705f8, 0x7079c and 0x6e68c, is internal
processing data. No R28 outer packet writer was qualified; neither
184 nor 780 bytes is asserted as R28 wire length. Public searches
did not establish a Gen5 R28 decoder. Existing R18 auxiliary byte
retention remains authoritative. The reference R18 spectral-source
pointer chain is closed; R28 body/field semantics, physical units
and cross-firmware equivalence remain open.

## Retained-data validation

Full reads of three existing MG capture logs, raw fd4b0005 notification
chunks concatenated separately per log, independent Format-1 header
CRC16 and inner CRC32 checks. Exact byte-identical R18 duplicates
collapsed per log (none found). No invalid JSON, CRC/length rejects,
skipped bytes or partial trailing data in these reads.

| Capture | Bytes | Valid frames | R18 | b97=0 | b97=1..254 | b97=255 |
|---|---:|---:|---:|---:|---:|---:|
| missing-r22_20261212_001347.log | 60359 | 64 | 15 | 8 | 7 | 0 |
| missing-r22_20261212_003550.log | 53609 | 57 | 14 | 11 | 3 | 0 |
| post-firmware-research.log | 92187 | 124 | 46 | 46 | 0 | 0 |
| Total | 206155 | 245 | 75 | 65 | 10 | 0 |

The 10 interior observations have codes 33 (3), 34 (1), 35 (1),
37 (1), 144 (3), 162 (1). All have both pSNR bytes 0x80,
no in-range oxygen code, and no declared count in 1..4. In the
65 zero group, 19 have both pSNR bytes 0x80 and 46 have a declared
count in 1..4. This is a small capture cohort, not proof of a
universal relationship: earlier full-archive census includes
165137 nonzero occurrences, 17706 with neither pSNR sentinel.
No R28 frames were observed in these three logs.

## Actual offline implementation

Extend the existing CRC-validated V18 relationship audit with
reference zero/interior/ceiling counts and per-raw-code joint
observations. Preserve prior aggregate counts and all raw archive
paths. The bounded 256-code vocabulary adds no per-record storage.
The pre-clamp bounds API is explicitly conditional on the pinned
reference terminal writer. No scaling, HR/cadence inference,
native scoring, decoder acceptance or firmware settings changed.

Three helper unittest cases passed in local Python 3.13.5 including
all 256 byte values. Exact tested blobs:
7de79b23013ea72f76415d820e9e76731387f4a6 (helper),
84241f911ffcf0da8050469b7a60c3a7dcf5ac85 (tests).
An additional full ZIP/CRC/mirror integration test was added;
the entire repo test suite and native CI remain pending.
No private raw records or firmware binaries are committed.


## Follow-up correction: real versus complex transform length

See [R18 spectral grid and gait separation](R18_SPECTRAL_GRID_20261214.md).
Direct initializer evidence at 0xa52d6..0xa52de and 0xa4bc4..0xa4bc8
proves that 0x400 describes the 1024-point complex transform, while
0x800 describes the 2048-point real input transform. The earlier
shorthand “1024 FFT” did not specify that distinction. The nominal
25 Hz real-input grid is 25/2048 Hz per bin and matches the exact
reference conversion literal 0.732421875 cycles/minute per bin.
Physical cadence and installed-firmware equivalence remain unqualified.
