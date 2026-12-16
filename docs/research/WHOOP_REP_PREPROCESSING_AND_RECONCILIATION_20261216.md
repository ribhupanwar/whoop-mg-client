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
