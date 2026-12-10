# Adaptive byte evidence — phase 1

## Provenance and limits

Pinned public references:
- [OpenStrap Gen5 decoder](https://github.com/OpenStrap/protocol/blob/c8f2d792dad14b1946e45509d34523615787fa03/lib/src/gen5_records.dart): inner 30–32 raw, 98/99 separate quantized PD means, 100/101 signed diagnostic sentinel.
- [NOOP sensor protocol](https://github.com/ryanbr/noop/blob/2a1de7609843b095505274ad6fc811757210be80/docs/PROTOCOL_SENSORS.md): frame 61–62 and 64 (inner 53–54 and 56) alternate counter and candidate override state.
- [wearable5.0 findings](https://github.com/LeonardSEO/wearable5.0/blob/a43505fa7357675ae4e48250188ce875cccf38b6/FINDINGS.md): independent capture and comparison evidence, with explicit open questions.
- Existing repository Ghidra evidence: docs/WHOOP_5802_GHIDRA_REPORT.md. No fresh 5.83.0 decompilation is claimed.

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
