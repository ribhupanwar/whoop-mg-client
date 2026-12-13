# V3 sensor caller and pSNR evidence (2026-12-13)

Source: owner PC diagnostic firmware-sensor-result-v3-20261213-204352-799462.log,
166496 bytes, read in full via STRAP-PC. Mapped SHA-256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80,
static mapped base 0x49000, 2820 functions. 17/17 target functions and
3 additional caller functions recovered without decompilation truncation.
The additional caller selection was bounded/truncated, not exhaustive.

## Sensor output handoff

The rebased executable cross-reference 0x906fa in 0x90644 calls 0xa1dd8.
The complete parent (36294 chars) and caller (6302 chars) are available.
For input event 0x19a and a nonzero context flag at +0x219, the caller
invokes the sensor-processing parent with a persistent output pointer.
The literal at file 0x479c0 is 0x10091ce0 (little endian e0 1c 09 10).
The caller checks the output float at +0x21c for NaN and clears it and
output byte +0xc on that path. File instructions 0x4790a..0x4791a
conditionally allocate an internal message and store the output pointer
at message+4, then call 0x9830c. This is an internal queue handoff:
the arguments include size 8, 0xffff and numeric 7. Do not infer
a BLE opcode or a wire packet type from that internal argument.
The downstream consumer is still unidentified. Direct queries for RAM
address 0x10091ce0 are outside the base-zero bridge query range; subsequent
function queries returned busy.

## pSNR producer and adjacent quantization

File instructions 0x5a0de/0x5a0ea call 0x69830 for two numeric channels.
0x5a0f6..0x5a112 pass those results through 0x5f9d0 and 0x5fb88 with
shift argument 0, writing bytes at output+0x449 and +0x44a. The existing
log evidence identifies these as pSNR A and B, respectively, with
0x80 on the alternate unavailable path. This is not yet a V18
inner[100:102] field-order proof.

The adjacent producer at 0x5a11e..0x5a14e calls 0x6979c for the same
two numeric channels, multiplies each returned float by the literal
0.03125 (file 0x5a37c), then calls unsigned quantizer 0x5fb3c with
shift 8 and writes output+0x44b/+0x44c. Quantizer decompilation and
literal pool 0x5fb80..0x5fb84 establish clipping at 0 and 255 and
conversion to an unsigned byte. This is an effective factor-eight
quantization of its input, subject to floating point arithmetic.
Physical meaning, calibration, wire destination and freshness remain
unresolved; do not name these fields as SpO2 or change V18 mappings.

Additional caller 0xb28f0 (file 0x698f0) uses the same 0x5f9d0 helper,
returns -128 before five updates, averages through update 59, and
from update 60 uses coefficients approximately 0.02 and 0.98.
The literal pool file 0x6998c..0x6999b confirms bounds -127/+127
and these coefficients. Its consumer and update cadence are not yet
established. Do not assume this is the per-second V18 pSNR producer.

## Physical capture and research implementation

Independently reassembled original FD4B0005 chunks from the complete
post-firmware-research.log (92187 bytes), validating format-1 header
CRC16 and payload CRC32: 124 frames, zero CRC failures, skipped or
trailing bytes; 46 exact-length V18 frames and 11 console frames.
Inner[100] ranged 34..36 and inner[101] 32..35. No complete pSNR
console message or corresponding fragment was observed; no aligned
physical pair is established, and the band is on firmware 50.44.1.0.

Added tools/firmware_psnr_evidence.py: bounded exact console parser,
signed raw values and -128 unavailable handling, and an explicit
two-order comparison on independently paired V18 inner bytes. Equal
values, sentinel values, and mismatches cannot prove field order.
No automatic alignment or physical provenance claim. Five isolated
synthetic unit tests passed; checked the repository source and test
Git blob hashes against the executed copies. No production decoder,
algorithm, UI, firmware installation, or BLE behavior changed.
