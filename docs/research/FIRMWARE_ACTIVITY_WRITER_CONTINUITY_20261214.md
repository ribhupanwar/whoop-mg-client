# Activity firmware writer evidence and cadence continuity (2026-12-14)

Reference expanded image SHA256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80 (50.41.1.0). All addresses below are file offsets; static mapping is +0x49000, not verified live runtime. No firmware modification or authenticity/installation claim.

## Exact R18 serializer

Direct Thumb reads of 0x4f294 and 0x4f33e..0x4f378 / 0x4f48a..0x4f4fc establish:
- internal context +0x1a12 is the default uint16 source of inner[49..50]. When the other output's byte +0x454 is nonzero, its uint16 +0x456 supplies inner[49..50], the context word is copied to inner[53..54], and inner[56] becomes 0x10. Otherwise inner[53..54] and inner[56] are zero.
- context +0x1a14 supplies inner[51] as a zero-extended byte; inner[52] is zero.
- context +0x1a15 supplies inner[55] only for unsigned values <=2. Other values are serialized as 255 via 0x4f4fa..0x4f4fc. This is not proof of sport labels or a calibrated gait enum.
- R22 tag-6 writer 0x68a74 independently copies context +0x1a12 to body[2..3] (inner[15..16]), +0x1a15 to body[4] (inner[17]), +0x1a16 to body[158] (inner[171]), and zero-extends +0x1a14 into body[159..160] (inner[172..173]); instructions 0x68b54..0x68b6c. The R22 byte is not subject to the inspected R18 range clamp. Do not infer same-record freshness or sport identity.

The sleep state routine 0x66bbc was independently decompiled: four internal states with 5/30-element motion/position windows and residence counters. Direct literal reads 0x66ea4, 0x66eb8, 0x66ecc, 0x66ee0 and 0x67070 establish binary32 0.03, 0.04, 0.025, 0.30 and 0.025 respectively. The physical units and complete execution cadence of these internal features are not established. Existing SleepDetect logic and scores unchanged.

## Bounded physical validation

Read the complete 92,187-byte post-firmware-research.log (session reports 50.44.1.0), reassembled only FD4B0005 raw notifications and independently checked Format-1 CRC16 and CRC32. 124 valid frames, zero checksum errors, discarded bytes, trailing bytes or malformed JSON. 46 distinct exact R18 identities, no conflicts; all activity bytes 0, override flags 0x10, sleep code 0, with no sleep mirror mismatch. No switching, running, swimming or labelled workout event was established in that cohort. Historical sample producer firmware is not independently established.

## Production safeguard and tests

The selected counter can change source independently of actual locomotion. ActivityDetect now calculates its trailing cadence within a continuous source-flag segment, also disallowing a delta at the first row of a new segment. Unknown provenance remains a distinct legacy segment; all-legacy and continuous known-source windows preserve prior behavior. HR/motion candidate confirmation, gait thresholds, daily step totals, sleep algorithms, raw persistence and security gates unchanged. Mixed-source session step totals remain governed by the existing StepCounter.total API; this change is limited to cadence evidence. Added matching Swift/Python synthetic regressions for alternating source false cadence, stable-source parity, source boundaries and missing metadata. No labelled physical switch cohort available; CI and real-world evaluation required.

Further work: locate writes to context +0x1a12..+0x1a16 across the full rebased image, trace their producer inputs and IPA consumers, and benchmark against owner-approved labelled workout/sleep windows. The bridge's current base-zero project lacks complete caller recovery and the WHOOP export CSV member reads failed. This is not full multi-sport reverse engineering.
