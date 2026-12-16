# WHOOP 5.83.0 exercise preprocessing and repetition reconciliation — STRAP research checkpoint 03

2026-12-16 | Documentation only. Companion to WHOOP_AUTO_SPORT_CLASSIFIER_DEEP_RE_20261216.md (#652). This report does not establish the general automatic-workout sport-ID producer; backend placement remains a hypothesis supported by negative local evidence and consumer traces, not a verified server implementation.

## Evidence provenance
Offline inspection of supplied WHOOP 5.83.0, build 805928, ARM64 Mach-O SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e; unslid virtual addresses, function starts, ARM64 disassembly, Swift metadata. No native execution, private capture, credentials, binary, model weights, label database or training data included. Only independently authored STRAP implementation should be considered.

## New executable evidence
| Finding | Address / scope |
|---|---|
| Fixed 50 Hz motion grid, linear interpolation | 0x106aa68f4–0x106aa6954; 0x106aa6a20–0x106aa6a4c |
| Conditional fourth-order Butterworth anti-alias path, independently checked unity DC and cutoff response | 0x106aa5b04–0x106aa5df8; 0x106aa66d0–0x106aa6778 |
| Raw six-axis fusion with Madgwick/Mahony alternatives, gyro degree-to-radian conversion, quaternion normalization and gravity subtraction | 0x106a8c05c–0x106a8c290; 0x106a93d64. Default selection and MG calibration unverified. |
| Exercise embedding input 100x9; acceleration and gyro vectors, magnitudes, gravity projection | 0x106ac03bc; 0x106a94ff0/950f0/951f0 |
| Rep input 300x11; acceleration and gyro vectors, gravity vector, two magnitudes | 0x106a9c3a8; 0x106ac1f2c |
| Independent exercise and repetition label ordinal registries, resolved by name, not shared ordinal or generic sport ID | 0x106ac59bc–0x106ac5b58; 0x106aa8430–0x106aa85bc |
| Detector NMS uses interval intersection/union | 0x106aa0438 |
| Live-to-final matching uses intersection / shorter interval, with consumed candidate detail | 0x106a81ab4; 0x106a81bd0–0x106a81c64; 0x106a81e10 |
| Detection, phase, hybrid modes confirmed by nested Swift enum and count dispatch | 0x10aa269ac; 0x106a83e74; 0x106a7f448 |
| Hybrid cardinality = NMS detections + accepted phases - distinct matched detector indices. Phase-relative overlap is a separate metric, selects greatest positive intersection; unmatched phase requires confidence. | 0x106a9fe7c–0x106aa0130; integer dedup 0x106abb62c |
| Provenance records count/source/detection count/phase count/phase confidence; separate live-count commit gate | 0x10aa27090; 0x106a819ec; 0x106a82250; 0x106a82c38 |

Hybrid can count multiple phase candidates matching one detector; this risks overcount when a single cycle splits. Seven independent synthetic interval arithmetic checks passed (empty, one match, split, confident extra, weak extra, two detections/one phase, no detections with weak phase). These are not real repetition accuracy tests. Default production thresholds, sensor presets, hardware units and final supported-label gate identity remain incomplete. Do not ship copied vendor parameters or code.

## Deduplication checkpoint — actual #651 head dd2f642401d58eb0e1d465a3fe4af784b2d91fd4
At inspection #651 remains open; four gym/continuous modules returned not found on main but exist at the exact PR head. Do not recreate these modules in a competing branch.

- Python gym blob b3d9cffda3b0779d345bea2fa868246356c93999 and Swift gym blob f91cac1ac1371a959d9e9a111aa9466d8b422a70 contain canonical 56D, hierarchical 62D/65D, RepEvent and existing 11-channel row builders (Python lines 931–961, Swift 887–913). Reuse, do not recreate.
- Existing builders accept sample rate but no timestamps, do not resample within that function, initialize gravity estimate using first up-to-one-second average (noncausal if emitting earlier samples without buffering), and zero-fill missing gyro axes. These are verified properties of the inspected functions, not proof that all callers exhibit the same limitations. Search other modules/callers before making a change.
- Existing class-conditioned rep selection uses the count-agreement rule (Python lines 1407–1409), not separate detector/phase interval matching. Existing RepEvent is not an independently trained second detector. Avoid treating two outputs from one algorithm as independent evidence.
- Continuous classifier implementation also exists on #651; no new continuous classifier needed based solely on this research.
- Phase 105–130 benchmark report in #651 is the comparison baseline, not independently rerun here. Participant-grouped folds must remain fixed; don't tune on final test.

## Implementation sequence after #651 integration
1. Recheck latest main and in-flight work, then reuse the existing feature builder. Add explicit calibrated timestamped source, strict monotonicity, segment reset, bounded memory, gap splitting, rate/quality provenance, causal anti-alias evaluation. Do not fabricate 6-DOF samples when gyro is unavailable.
2. Evaluate calibrated independent 9/11-channel adapters and gravity estimation against the existing 56D/65D shadow baselines, including first-sample behavior and left/right wrist transfer. No vendor constants in shipping code.
3. Compare conservative one-to-one interval reconciliation and an independently designed shadow hybrid. Report detector count, phase count, matches, disagreements and abstentions; never silently alter the displayed count or auto-save.
4. Unit tests: rate/chunk invariance, gap/discontinuity, unit conversion, missing gyro, nested/duplicate intervals, split/merge, confidence rejection, long-run bounds, backward compatible JSON. Real held-out RecoFit/MM-Fit, DSADS/MHEALTH and paired native MG validation required.
5. Native Swift/XCTest and protocol/algorithm-regression CI before readiness. No protected physiology, BLE, UI, persistence or guard changes in this documentation PR. No unresolved classifier/threshold promoted.

This checkpoint is research documentation, not a new algorithm implementation or authorization to merge unvalidated changes.


## Checkpoint 04 — realtime IMU data, signed scale, timestamp and strict shape gate (new)

### Deduplication and scope
The existing docs/research/IPA_IMU_SERIALIZER_LAYOUT_20261214.md already establishes Type 51/52 candidate serializer fields (24-byte header, six axis arrays). It explicitly left signedness, scale, and acquisition timestamp interpretation unresolved. The following extends the **realtime IMU app consumer** evidence, not historical R21/R22 wire parser admission. Physical Type 51/52 capture still required.

### Verified executable chain
- RealtimeIMUData protocol descriptor 0x10a9821b8, IMUDataWrapper descriptor 0x10a982294, conformance 0x10991b1c0, witness table 0x10b5929b0. Reflection names timestampEpoch, sequenceNumber, subSequence, accelRange, gyroRange, imuSampleRate, counts, six axes. Wrapper getter offsets independently corroborate ordering: timestamp low32/high16 (0x101b8c5fc), sequence +8, subsequence +12, ranges +14/+15, rate +16, counts +18/+20, arrays +24 through +64. The raw consumer uses those exact witness slots.
- MotionSampleTransformer function 0x1069dee80 selects accelerometer full-scale table codes 1..4 (2,4,8,16 g; table 0x10b889ab8) and gyro codes 1..5 (125,250,500,1000,2000 degrees/s; table 0x10b889b00). Unknown codes and zero rate return no samples (0x1069deed4–0x1069def60, 0x1069df4b8). At 0x1069df3dc–0x1069df450 all six words are sign-extended from Int16, multiplied by configured full scale and 1/32768. This is direct evidence for signedness and range scaling at this consumer; it is not hardware calibration.
- Timestamp for sample i: low32 seconds + high16/32768 + (subSequence * max(declaredAccelCount, declaredGyroCount) + i)/sampleRate. Evidence 0x1069df154–0x1069df238 and 0x1069df458–0x1069df478. Epoch semantics and whether changing packet lengths are ever admitted in a real session still need physical verification.
- MotionSampleValidator function 0x1069e1ccc checks both declared counts nonzero, exact equality of each of six axis array lengths to its own declared count, and equal accel/gyro counts (0x1069e1d38–0x1069e1e94). Caller at 0x1069e0620 gates transform at 0x1069e062c on validator success, then constructs per-sample timestamp and two vectors and emits them via continuation (0x1069e0648–0x1069e06cc). Transformer separately bounds iteration to minimum of declarations and array lengths (0x1069def90–0x1069df150), but no partial output reaches this known validated emission path.
- Module MotionTrackingProvider contains MotionTrackingOrchestrator, MotionEngineEventHandler, strength-specific Workout/WorkoutSet (exerciseID, measurement, autoDetection), StoredSetAutoDetection (detected reps and top predictions), and MotionTrackingSessionRequest (activitySessionID, template, strapPlacement). Descriptors 0x10aa2426c, 0x10aa240e4, 0x10aa24004, 0x10aa2458c, 0x10aa2411c. CardioActivity 0x10aa23dbc has ID and start/end only; not sport-ID prediction output. These schema findings strengthen separation of exercise tracking from general WAD, but do not complete the event call graph or prove a server-only classifier.

### Independent checks and STRAP implication
- 27/27 signed rail/zero arithmetic checks across all nine full-scale ranges; 8/8 fractional timestamp math checks across 25/50/100/400 Hz. Synthetic only. Variable-length subsequence example (10 samples then 5 at 100 Hz, same epoch) reorders timestamps by -40 ms if naive sequence formula is used. This is a hypothetical robustness case, not a reproduced device fault. Enforce timestamp monotonicity, discontinuity detection and reject/qualify anomalous frames in independent STRAP adapter.
- Existing main Gen5IMUBuffer.swift historical R21 accel range code 3 uses 1/4096 g and gyro code 5 uses 2000/32768 dps. These coincide numerically with recovered realtime range codes (8g and 2000 dps), corroborating the observed historical configuration but NOT proving universal firmware mapping. Keep existing historical scales, metadata and gates unchanged until paired physical validation. R22 tag-6 remains a separate path.
- Next: trace actual Type 51/52 IMUPacket-to-RealtimeIMUData adapter and confirm native wire captures; resolve wrist placement mapping and end-to-end exercise event routing. No production code, BLE, firmware, protocol acceptance or physiological changes.


## Checkpoint 05 — dedicated IMUPacket reader tables and direct realtime conformance

### Dedup first
Read current main docs/research/IPA_IMU_SERIALIZER_LAYOUT_20261214.md and DEDICATED_IMU_LAYOUT_AND_RECEIPT_PROVENANCE_20261214.md, plus WHOOP_WAD_PUBLISHED_DECISION_STATISTICS_V61_20261214.md. The first already linked packet types 51/52 to IMUPacket descriptor 0x10a978bb8 and inferred a 24-byte header from the writer, explicitly leaving direct reader table bytes, physical scale and timing unresolved. The second preserves competing 20/24-byte reader hypotheses and receipt/acquisition distinction; no live Type51/52 evidence. The third already documents wear configuration metadata. None of those is counted as a new finding. Default-branch code search for RealtimeIMUData and 10991b0e8 returned no matches (search coverage is not exhaustive across all branches). Checkpoint 04 already recovered the scaling/timestamp consumer; the new result below is its exact type binding and actual reader tables.

### Direct type conformance — no longer merely a wrapper inference
- RealtimeIMUData protocol 0x10a9821b8 has two conformances. In addition to IMUDataWrapper, conformance 0x10991b0e8 has indirect type descriptor reference (flags 0x8), at 0x10bab8cd8. Mach-O chained pointer raw 0x001000000a978bb8 resolves to IMUPacket descriptor 0x10a978bb8; table 0x10b5926c8. Verified actual getter instructions: slot 1 at 0x1018659e0 loads epoch low32/high16 from object +4/+8; slot 2 sequence +12; slot 3 subsequence +16; range slots +18/+19; rate +20; counts +22/+24; six axis array pointers +32..+72. Those match the slot ordinals used by MotionSampleTransformer 0x1069dee80 and MotionSampleValidator 0x1069e1ccc (checkpoint 04).
- Thus the dedicated IMUPacket type itself implements the realtime IMU consumer interface; this is executable and conformance evidence, not just a shared field-name guess. It does not by itself show both packet identifiers are emitted in the same live subscription, nor that every Type52 historical packet is delivered to the engine.
- Separately the envelope adapter at 0x101b8c60c selects two decoded branches (0x101b8c8f0 / 0x101b8ca70) and materializes an IMUDataWrapper existential with the other witness table at 0x101b8c65c–0x101b8c66c. Caller at 0x101b8db1c checks a nonempty result before appending it to a downstream collection. Exact envelope revision identities at this adapter remain open; do not equate this path to R21 or types 51/52 without proof.

### Actual IMUPacket reader table data
- 0x10192ed60 indexes offset table 0x1098e0678 and mode table 0x1098e0710 by ordinal. 0x10192ed80 indexes size table 0x1098e0728 and mode table 0x1098e07c0. These raw binary tables are directly read, not reconstructed from serializer output.
- Fixed field ordinals 0..12 offset list: 0,1,2,3,4,10,14,16,17,18,20,22,24. First 12 size list: 1,1,1,1,6,4,2,1,1,2,2,2. Reads of ordinal 0..11 start at 0x10192ee64 through 0x10192f18c.
- Ordinal 12 starts at inner byte 24. Later ordinal offset modes reference preceding ordinal (13..18 reference 12..17 in the table). Dynamic array widths supplied by 0x101930628–0x101930674 are 2*A for ordinals 12..14 and 2*G for 15..17, where A/G are declared counts. Consequently six array starts are 24, 24+2A, 24+4A, 24+6A, 24+6A+2G, 24+6A+4G. Nominal payload before padding is 24+6A+6G. Tail parser checks padding length <=3 (0x101931e30) and iterates remaining bytes with failure path for nonzero byte (0x101931ef8–0x101931f18; Swift Data iterator identified from import symbol).
- This is independent reader-side confirmation of the previously writer-derived 24-byte layout for this binary. Internal Swift object offsets above are not serialized inner offsets; do not conflate them.
- Prior report had not decoded actual table bytes. No device output captured by this iteration. Do not silently switch the STRAP live reader or derive physiology/automatic classification from unverified frames. In particular, Type52 historical acquisition clocks must not be replaced by phone receipt time.

### Independent checks and next action
20 synthetic arithmetic span/padding cases checked (five count pairs x 0..3 padding lengths, including unequal and empty counts). All pass. These are not wire CRC tests, runtime parser tests or physical captures. Existing source continues to require strict equal nonzero six-axis counts at the motion-emission gate (checkpoint 04). Qualify packet revision and route, compare against a physical CRC-valid Type51/52 capture, reject competing shape/unknown range, store acquisition and receipt separately, then evaluate a shadow adapter with gap and provenance guards. Keep historical R21/R22 decoder unchanged. General automatic sport-ID producer and runtime wrist axis transform remain unresolved.

