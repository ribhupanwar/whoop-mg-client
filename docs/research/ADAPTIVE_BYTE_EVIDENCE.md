# Adaptive byte evidence — phase 1

## Provenance and limits

Pinned public references:
- [OpenStrap Gen5 decoder](https://github.com/OpenStrap/protocol/blob/c8f2d792dad14b1946e45509d34523615787fa03/lib/src/gen5_records.dart): inner 30–32 raw, 98/99 separate quantized PD means, 100/101 signed diagnostic sentinel.
- [NOOP sensor protocol](https://github.com/ryanbr/noop/blob/2a1de7609843b095505274ad6fc811757210be80/docs/PROTOCOL_SENSORS.md): frame 61–62 and 64 (inner 53–54 and 56) alternate counter and candidate override state.
- [wearable5.0 findings](https://github.com/LeonardSEO/wearable5.0/blob/a43505fa7357675ae4e48250188ce875cccf38b6/FINDINGS.md): independent capture and comparison evidence, with explicit open questions.
- Existing repository Ghidra evidence: docs/WHOOP_5802_GHIDRA_REPORT.md. See the read-only 5.83.0 binary check below; no fresh full Ghidra decompilation is claimed.

The new V18 fields preserve raw bytes, not inferred clinical units or a new
step, oxygen, sleep, respiration or HR-quality algorithm. Older saved samples
decode without auxiliary fields; this change does not rewrite them or choose
a different winning sample. Full archive reprocessing remains a separate task.

## Native tracking

RawPipelineDiagnostics now collects source-characteristic/type/raw-secondary-byte/
length grouped observations for 0x2F and 0x2B, before downstream decoder routing.
This is an intentionally bounded runtime diagnostic: first 16 observations per
layout, then every 64th; at most 16 layouts. All layout occurrences and skipped
new-layout occurrences are counted. Small layouts cover every position; large
V20/V21 layouts cover their metadata, not every waveform byte. Other large
layouts cover their leading/trailing bytes. The raw capture archive remains the
authoritative full payload; raw write counters are not durable-write guarantees.

The native export includes offsets, sampled count, minimum, maximum, nonzero count
and four 64-bit masks of observed byte values. Counts are occurrences, not unique
physical measurements. Do not infer field semantics from changing values alone.
No extra SQLite transaction, command, cloud call or GUI change is introduced.

## Next qualification

Track each unknown offset against HR/RR/cardiac evidence, step-counter behavior,
optical paths and IMU data with same-device, time-aligned replay. Cross-revision
joins must reject ambiguous source identity and conflicting observations. Validate
on separately retained captures and use only independently qualified fields in
physiological consumers. Never equate a patent or a reference decoder with a
verified firmware-specific interpretation. No new real-corpus validation or native
device performance benchmark is claimed in this PR; new CI and owner review required.

## Recovered historical offset evidence and independent 5.83.0 binary check

The owner's 5.83.0 IPA was opened read-only. The Mach-O is ARM64, 218,610,240
bytes, and LC_ENCRYPTION_INFO_64 cryptid is zero. Static string/reflection
inspection and small ARM64 instruction slices were performed using Python and
LLVM, not a fresh full Ghidra decompilation. These are image virtual addresses,
not offsets in a BLE record:

| Address | Observed string |
|---|---|
| 0x109e6f3a0 | Spectrum Information Packet (R28) |
| 0x109e6f3f0 | Processed Steps Data (R24) |
| 0x109e6f410 | Maverick Research Data (R22) |
| 0x109e6f430 | Raw Optical Data (R20) |
| 0x109e6f470 | Processed PPG Data (R18) |
| 0x109e6f490 | Filtered ECG Data (R17) |
| 0x109e6f4b0 | Raw ECG Data (R16) |
| 0x109e76810 | RRIntervalsPaddingBytesNotAllZeroes |
| 0x109e76860 | RRIntervalsCountTooLarge |
| 0x109e849e0 | MaverickRawImuData |

These labels establish the app recognizes the categories, not a complete
wire parser or validated physiological scale. In particular, R24 cannot be
assumed to use the R18 layout merely from a name. The RR error strings and
Swift reflection names alone do not establish that the same validation applies
to R18 historical packets rather than realtime HR packets.

An earlier conversation claimed Type 51/52 revision-1 counts at inner 20/22
and samples at 24, with function address 0x10192ede4. Other earlier work
reported inner 16/18 and arrays at 20. The 5.83.0 binary does contain executable
ARM64 instructions at 0x10192ede4; the inspected slice does not establish its
association with the claimed raw IMU layout. Keep both reports as hypotheses;
do not activate either without verified parser cross-references and real frames.

The 10 December V20 correction uses inner 17 as the leading block flag and
inner 18 as the count; both conventions refer to the same descriptor. Prior
V20 waveform offsets remain unchanged. All offsets in this PR exclude the
eight-byte Gen5 wire header.

Alternate public references were compared, including the newer NOOP community
wire-contract corrections and OpenStrap Edge release notes. They confirm the
need to preserve generation/shape identity and avoid rejection of complete
V18 records because one field is absent. No alternative source verified a
complete R28 payload, Type 51/52 physical scale, or the semantics of inner
24/26/27/32/97. The auxiliary data remains diagnostic-only.

## Phase 2: all observed packet families and complete-position replay

All parsed nonempty packet families now enter the bounded native layout tracker,
including Type 40/51/52 and unknown type values. Known sensor shapes up to 4096
bytes sample every position (first 16, then every 64th frame); larger streams
sample leading/trailing positions. The total tracked offset budget is 16,384
and the layout cap is 64. New layouts exceeding the offset budget are count-only;
additional frames exceeding the layout cap are counted. Control, event, console
and unclassified types are count-only in native exports to avoid leaking
identifiers in byte-distribution summaries. Raw capture remains authoritative.
This is not continuous raw durability and does not make every observed value a
decoded physiological measurement.

R22 v9/sub0 now exposes reference-documented raw metadata group and bit fields
in Swift and Python, without assigning units or using the ambiguous 0x0c00
pattern as a definitive availability indicator. See the pinned NOOP R22 metadata
refinement. Actual R22 hardware output remains unobserved in the retained census.

The retained CRC-valid capture matrices inspected on 2026-12-10 yielded:

| Revision | Frame occurrences | Inner bytes | Varying offsets | Constant offsets | All-zero offsets |
|---|---:|---:|---:|---:|---:|
| R18 | 1576806 | 112 | 73 | 39 | 35 |
| R20 | 21442 | 2128 | 450 | 1678 | 1639 |
| R21 (43 + 47) | 21443 | 1232 | 1211 | 21 | 12 |
| R26 | 51916 | 76 | 71 | 5 | 2 |

These are occurrence-level min/max scans across every offset of the existing
CRC-checked matrices, not unique sensor records or evidence that constant
positions are reserved. They do not constitute a fresh complete ZIP replay.
The materialized archive available in this environment is truncated; no claim
of full new archive coverage or fresh Ghidra decompilation is made. The complete
prior census had 1,967,603 validated frame occurrences across 9 packet types,
with no observed Type 51/52. The raw captured sensor offsets cannot establish
unseen revision layouts or physical scaling.

## Phase 3: additional exact-width reference fields

The pinned NOOP sensor contract describes the alternate source bit and independent hold bit in R18 inner 28, four two-bit groups in inner 73, and the hardware/software counter selection convention for inner 49–50, 53–54 and 56. The native and Python decoder expose separate diagnostic counter candidates, preserve the original step counter, and withhold a hardware candidate on contradictory inactive-override records. The upper state group and quality bit 6 are raw, not a physiological enum. R22 v9/sub0 exposes every remaining documented body region: prefix words, anchor bits, raw signed deltas, suffix word, complete packed metadata including bit 3, flag, reserved byte, channel and the exact opaque tail. No future layout is coerced to v9. These are reference-derived interpretations with synthetic regression coverage, not new device calibration or native execution results. Earlier retained V18 evidence supports the observed override flag, but R22 output is still absent from the physical corpus. Do not convert WHOOP 4 R24/R25 offsets into Gen5 layouts. R18 24/26/27/32/97, other unknown fields, R11/R12/R19/R24/R25/R28 schemas and format 2 remain unqualified.

## Phase 4: sampled V18 relationship counters (not semantic promotion)

The raw auxiliary vector already preserves offsets 24/26/27/32/97. The RR
slots are inner 16–23 (wire 24–31), not inner 24–31. Do not change the existing
RR decoder. The diagnostic layout summary now counts matches and contradictions
between inner 24 bit 6 and inner 28 bit 6, and between inner 27 bits 5–6 and
inner 73 bits 4–5. It also records group denominators for byte 32 == 255 versus
other values and byte 97 == 0 versus nonzero, with valid declared RR presence,
either/both pSNR 0x80 sentinel presence, and in-band oxygen candidate counts.
These are observed occurrences on the existing bounded sampling cadence, not
unique records or a full archive replay. Counts are isolated by layout and
characteristic. No group may reject data, replace a state, or gate scoring.

No physiological meaning, scaling, or mandatory equality is asserted for these
unknown fields. Inner 26/27 combined timing semantics remain unqualified.
R11 exact wire offsets, R12/R19/R24/R25/R28 Gen5 schemas, R22 v8, and Format-2
framing remain next research priorities; do not dispatch a guessed layout.
Native compilation and fresh physical replay are separate verification gates.

## Phase 5: WHOOP 5.83.0 static body and envelope evidence

Independent reinspection of the owner's complete recovered ARM64 executable
(build 805928; SHA-256
`c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e`).
No proprietary binary or private capture is included in the repository.

- R11 reflection descriptor `0x10a978c60`; channel descriptor
  `0x10a978c7c`. Parser body evidence from `0x101945ee8`, channel
  offset helper `0x1018611bc`, channel parser `0x101947ec8`.
  Body-relative 425-byte blocks begin at 0, 425, 850 and 1275. Each
  includes a 25-byte metadata prefix, 50 signed i32 readings at +25 and
  another 50 at +225. Ambient metadata begins at 1700, 50 signed i32
  readings at 1709. Keep up to three zero padding bytes as observed
  static parser-body candidate; do not infer the body start in a BLE
  frame, actual sample count/rate, wavelengths or physical calibration.
- Format-2 descriptor `0x10a976b44`, parser `0x10189412c`, offset
  helper `0x1019329dc`: frame/revision at 0/1, u16 length at 2,
  destination/source at 4/5, u16 header CRC at 6, payload at 8, category
  selector byte at 9, trailer at length-4. Length comparison at
  `0x101895210`; header CRC call at `0x101894d6c`; payload CRC call
  at `0x1018953dc`. The research helper validates length and CRCs
  but not category validity, firmware negotiation or ACK semantics.
- In the same Swift reflection type table (31,498 nonempty descriptors
  inspected), `StrapSensorDataType` at `0x10a976db0` names R9, R10,
  R11, R12, R16, R17, R18, R19, R20, R21, R22, R24, R25, R26, R28.
  Named RawDataPacketRev structures found only for 10/11/20/21.
  `StrapSensorDataEnvelopePacket` at `0x10a976d78` retains a payload;
  `StrapHistoricalDataPacketEntry` at `0x10a985540` has packet type,
  frame revision, seconds, subseconds, payload CRC and data.
  `UploadSipDataRequest` at `0x10a985024` has file URL and hardware/
  firmware/DSP/binary revision metadata. The binary contains
  `/pip-metrics-service/v1/sip/upload` at `0x109e84190`.
  This is strong evidence for a raw storage/upload architecture, NOT
  proof of every runtime path or absence of an inlined parser.
  No R19/R24/R25/R28 body schema is established.
- R22: current NOOP sensor and configuration documentation confirms a
  188-byte wrapper with emitted variant at frame 21 and subversion at 22.
  The v8 body is still unqualified. Retain the complete raw frame and
  opaque body; never apply v9 interpretation to v8. Firmware-specific
  readback and physical acquisition are still required.
  Sources: https://github.com/ryanbr/noop/blob/main/docs/PROTOCOL_SENSORS.md
  and https://github.com/ryanbr/noop/blob/main/docs/PROTOCOL_CONFIGURATION.md.

New helpers are offline research only, with constructed-fixture regression
coverage. The existing production format-1 reassembler, command handling,
BLE activation, physiological computations, and native routing are unchanged.
Real R11/R22/Format-2 hardware frames and native CI are not claimed.

## Phase 6: acquisition identity and archive boundary

Independent review of the active #556 head found that structured revision
persistence accepts only a qualified allowlist and that R24's alias label
and fixture lengths are not evidence of a Gen5 wire schema. Coordinate
that archive fix on #556; do not weaken its validation or claim durable
retention from a sampled diagnostic counter. The offline research identity
helper accepts CRC-verified complete format-1 historical/raw frames without
that revision allowlist, including R28/R19 and future selectors. It preserves
the entire inner and wire frame, without assuming timestamp or sensor fields.

Native sampled byte evidence now distinguishes the actual R22 emitted
version/subversion at inner 13/14 for exact 176-byte historical wrappers.
Older exports keep their previous pooled layout keys. The new suffix is
`|variant=V.S`; no configuration value is treated as emitted data. Unknown
sizes stay opaque. Existing layout count and offset budgets remain enforced.
No new database writes, history ACK changes, configuration writes, sensor
consumer changes or clinical interpretations are introduced.

Cross-check of public research, 2026-12-10:
- NOOP PROTOCOL_SENSORS.md identifies the 188-byte R22 wire wrapper, not
  the 112-byte R18 or 76-byte R26 inner record. WHOOP 4 v24/v25 are distinct
  from unverified Gen5 R24/R25 layouts.
- NOOP PROTOCOL_CONFIGURATION.md reports that on its 50.42.1.0 reference
  firmware, R22 master 1 permits publication; 0/2 do not. Version
  preference order is 9,6,5,4,3,2,1 with runtime fallback; v8 selection
  remains unresolved. Older official-app writes in NOOP issue #103
  do not independently establish effective state. The older 40-byte
  command body is not evidence for the newer 65-byte semantic contract.
- NOOP WHOOP5_DEEP_DATA.md reports that firmware console sequence is u8
  at frame byte 9, not a u16 record counter. Console text can indicate
  producer activity but is not a numerical physiological result.

Sources:
https://github.com/ryanbr/noop/blob/main/docs/PROTOCOL_SENSORS.md
https://github.com/ryanbr/noop/blob/main/docs/PROTOCOL_CONFIGURATION.md
https://github.com/ryanbr/noop/blob/main/docs/WHOOP5_DEEP_DATA.md
https://github.com/ryanbr/noop/issues/103

R28/R19/R24/R25/R12 exact body layouts, R22 v8 semantics, and actual
emission remain unqualified. Tests are constructed fixtures; fresh native
execution, complete archive replay and actual hardware capture are not
claimed for this change.
