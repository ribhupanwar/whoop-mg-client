# V61 — R22 auxiliary field and workout-boundary exclusion

Owner requests sensor-to-sport assignment and exact start/end, not processor placement or another independent classifier. Fresh bounded Thumb instruction reads at file offsets 0x4c05c, 0x4ec24, 0x1bf3c, 0x1c59c, 0x1c5ea, 0x1c604, 0x68b54. Reference expanded 50.41.1.0, previously pinned SHA256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. No independent fresh hash of the full binary, installed 50.44.1.0 equivalence or runtime mapping established. Preserve #627 hardware register findings and prior R22 layouts.

## Newly qualified neighboring bytes

- 0x4c05c..0x4c066 loads acquisition context from object+0x100, adds 0x1554, calls 0x4ec24.
- 0x4ec28..0x4ec32 sets r1=0, stores zero word at caller sp+0 and zero halfword at sp+4. At 0x4ec36 a separate 24-byte region sp+8 is passed to the previously identified fill helper. At 0x4ec3a..0x4ec3c passes sp to 0x1bf3c; that entry is a tail branch to 0x1c59c.
- 0x1c59c..0x1c62c preserves the supplied output pointer in r4 and passes only its own stack-local pointers to step-count, cadence and gait register readers. Its direct destination writes are strh at 0x1c5f4 to [r4], strb at 0x1c5fa to [r4+2], strb at 0x1c600 to [r4+3]. No write to the supplied output+4/+5 is present on the inspected routine path. Thus normal successful return leaves the caller-initialized halfword at sp+4 zero, subject to ordinary noncorrupt execution and no unobserved aliasing.
- 0x4ec42 skips copying on nonzero return. On zero return, 0x4ec44 loads the halfword at sp+4, 0x4ec4a stores it at destination+0x4c2; 0x4ec48/4ec4e copy the first four bytes to destination+0x4be. Combined normal context offsets +0x1a12..+0x1a17: count/cadence/gait, then two zero-initialized bytes.
- R22 tag-6 0x68b5a..0x68b5e loads input subobject+0xa16 (context+0x1a16) and writes body+0x9e, inner[171]. This newly establishes that normal successful acquisition supplies zero to this context byte. It is NOT sufficient to establish zero for all emitted records: intervening writers, alternate/transformed contexts and firmware versions remain unqualified. Do not discard the raw byte or assert it is permanently reserved.
- 0x68b62..0x68b6c copies gait and raw cadence as previously documented. No new activity state or sport ID discovered.

## Acquisition timing is not workout timing

0x1c5b4/0x1c5be/0x1c60c read count repeatedly; 0x1c5c4..0x1c5d8 compares two local count snapshots and controls retry index against six, with r6 forced to five on exhaustion. 0x1c5e0 and 0x1c5ea separately read cadence and gait. 0x1c616..0x1c628 returns code three when the compared count values differ, status is otherwise zero and the exhausted retry marker equals five. These are acquisition consistency/error checks, not a six-second or five-second workout-duration threshold. 0x4c06c branches away on nonzero acquisition return. No original onset/end timestamp generator proven here.

## Scope and remaining evidence

Current branch V58 sport-upstream report already excludes the countryCode catalog route as sensor classifier evidence; V59 reconciles 45 public automatic labels to legacy IDs, not model column order. Known IPA string codecs, date/ID DTOs, hardware gait and two exercise CoreML inference routines do not prove whole-workout producer. This fresh static finding narrows one formerly unassigned activity-adjacent byte without turning it into invented activity metadata. Exact general sport choice and start/end rules remain unresolved; no repeated archive replay or generic scanner added. No production change, private weights, device operation, native tests or physical capture. Keep #640 research draft.
