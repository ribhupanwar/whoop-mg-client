# WHOOP 5.83.0 activity consumers and firmware producer investigation — 2026-12-14

## Direct IPA inventory

The STRAP-PC bridge reused the existing hash-verified Ghidra ARM64 project for main binary SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e (218,610,240 bytes). 210,741 functions and 31,559,295 instructions were indexed in that existing project; this investigation did not run a new full analysis.

All 6,753 ZIP member entries were enumerated through non-overlapping bounded inventory pages. The following are actual paths in the 5.83.0 IPA, not assumptions transferred from 5.80.2:

- MotionTracking_V2DetectionCoreML.bundle/ActivityClassifier.mlmodelc, ActivityClassifierEnterprise.mlmodelc (each weights/weight.bin 2,465,792 bytes).
- RepDetector.mlmodelc, RepDetectorEnterprise.mlmodelc (each weights/weight.bin 1,310,720 bytes).
- ActivityClassifier.class_names.json (7,782 bytes), ActivityClassifier.centroids.bin (2,508,800), ActivityClassifier.centroid_class.bin (9,800).
- RepDetector.class_names.json (5,747), RepDetector.zscore.json (857).
- WhoopMotionTrackingProvider_WhoopMotionTrackingProvider.bundle and WhoopActivityDetectionSettings_WhoopActivityDetectionSettings.bundle.

This establishes bundled client-side model artifacts, not their inputs, actual callers, class content, usage for automatic sport detection, or equivalence to on-band classification. No model files, weights, proprietary executable bytes or account data were exported. The scoped bridge does not expose arbitrary IPA member reads. Exact-name Ghidra lookups for saveWADActivity, startGhostActivity, autoActivityRecs, startActivity and endActivity all returned name_not_indexed. This is not proof the corresponding behavior is absent.

The 5.83.0 protocol metadata seeds from prior repository research 0x10a976db0, 0x10a976d78, 0x10a978bb8, 0x10a9794c4 returned respectively 11, 9, 8, 7 xrefs, all data references without enclosing executable functions. A further lookup of six descriptor references likewise did not establish a callable parser. Do not transplant executable addresses or heuristic thresholds from older app releases.

## Independent retained physical cohort

Read eight disjoint 16,000-byte windows from the 20261117-073348 retained capture at offsets 400000,1000000,2000000,4000000,6000000,8000000,10000000,12000000. Reassembled FD4B0005 chunks only; verified both CRCs. 187 CRC-valid frames, 169 distinct exact R18 records, no checksum/JSON/reassembly errors, identity conflicts or sleep-mirror mismatch. Gait: 169 code 0. Coarse sleep codes: 22 WAKE, 22 STILL, 125 SLEEP. Source flags: all 0x10. 161 exact consecutive timestamp/index/fraction pairs; no state, gait or counter-source transitions among those pairs. No R22 in these windows. Historical producer firmware and sport labels not independently established. This overlaps earlier archive sampling and must not be added to prior counts. No actual swimming, running or gym ground truth in this cohort.

## Native/Python safeguard

Reference firmware R18 inner[56] emits only 0 and 0x10 in the verified serializer. The previous activity-only continuity fix used the optional interpreted Boolean, conflating absent legacy metadata with a present unknown value. Now raw provenance partitions cadence runs and an unsupported present code cannot supply step-derived cadence; HR/motion evidence remains independent. Daily step accumulator, raw history, sleep boundaries, physiological formulas and security gates unchanged. Two additional synthetic regressions check unsupported source and transition into legacy continuity. Native and repository CI required.

## Next executable search

Added two owner-run, read-only Ghidra scripts using the pinned program identities. StrapActivityIndex5830.java indexes relevant symbols, defined strings and bounded xrefs on the existing 5.83.0 project. StrapFirmwareActivityWriters.java scans analyzed ARM Thumb immediate operands near +0xa12..+0xa16 and +0x1a12..+0x1a16, reports load/store/address-construction candidates and caller xrefs. These are not exhaustive data-flow analysis: register base and reachability must be checked before assigning semantics. Both write one new bounded diagnostic log, refuse overwrite and reject wrong program SHA. They do not modify the analyzed project or device. Script execution is not exposed by the installed bridge; Ghidra compilation and actual index output are pending. Firmware project queries returned busy during this investigation. Full producer/IPA consumer linkage, exact per-sport labels, and labelled start/stop timing are unresolved. No proprietary model is imported into STRAP.
