# Adaptive motion predictor and model input provenance — 2026-12-14

Pinned expanded 50.41.1.0 SHA256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. File offsets only; runtime mapping, physical 50.44 equivalence, authenticity and installation authorization not established.

## Descriptor structure and arithmetic

Direct Thumb and fresh decompilation at 0x67dcc show 15 coefficients, zero regularization (literal 0x67e0c = 0), coefficient pointer +8, prior sample pointer +0xc, and float field +0x10. At 0x68168, the 0x67ed4 routine uses an ordered concatenation of 15 prior averaged positions and 25 current positions to form 25 sliding windows of length 15. The target is the current 25-position vector. Subtract the predictor output at 0x681ba..0x681ca; sum residual squares at 0x681cc..0x681d4; store at +0x10 (0x68182). This direct instruction resolves the decompiler's misleading +8 field assignment.

0x68190 computes the transpose projection using the same sliding-window dot routine with 15 rows and 25 terms. 0x68194 passes five iterations to 0x67f98. Verified 0x68048, 0x68058, 0x680ce..0x6811c implement a conjugate-gradient-style correction for A^T A, with the regularization term from +4 (zero in the observed initializer), dot products with float32 FMA, epsilon 0x2edbe6ff (~1e-10), and at most five iterations. 0x681d6..0x681fc adds the correction to each stored coefficient and advances prior history to the final 15 current values. Residual energy is measured BEFORE update. Explicit state and finite inputs are mandatory in the new reference. It rejects negative/nonfinite solver denominators and invalid input rather than attempting to reproduce firmware fault behavior. No claim of bit-exact Python arithmetic, actual initialized coefficient values, runtime state or raw R21 input equivalence.

## Model inputs

0x73624..0x73650 copies three 15-word coefficient arrays through descriptor pointers +8, +0x1c, +0x30. 0x73714..0x73740 accumulates three processed-axis sums of squares. 0x736a8..0x736b6 copies descriptor floats +0x10/+0x24/+0x38, the verified pre-update prediction-error energies. Therefore the 51-slot layout is 45 adaptive prediction coefficients (15 per input axis), 3 accumulated input energies, 3 prediction-error energies. The 45 -> 15 -> 10 -> 10 -> 1 quantized model consumes the 45 coefficient values (0x678fa..0x67906, initialized dimensions in 0x68234). Exact input coordinate orientation, processed-vs-raw mapping, live state timing and neural weights remain unresolved.

## Second model consumer: not established as sport recognition

Fresh 0x636ec -> 0x67808 call at 0x63c5a passes the same processed float arrays. 0x60314 calls 0x636ec and rounds the primary output (0x60456..0x6047a); its xref 0x5889e and 0x589be..0x589c2 store it at signal output +0xc. The R18 full-frame writer 0x4f2f8..0x4f2fa copies that byte to full-frame +0x16, i.e. inner[14], the heart-rate field. The separate quantized inference thus runs in a processing path feeding heart-rate output. This proves caller context, not a particular probability meaning, causal HR correction, or sport class. Gait context +0x1a15 producer is not located.

## Completed physical replay

The previously partial 012227 log is now 159501 bytes and has a session-end marker for firmware 50.44.1.0. Reassembled original command/event/data chunks independently: 230 CRC-valid frames, 54 received R18 frames, 27 distinct R18 records, 27 replays, zero conflicting duplicates, CRC rejects, skipped bytes, malformed lines or residual bytes. Same unique set as the preceding partial snapshot. Flag 16 in all 27; gait 0/1 counts 18/9; cadence high byte zero in all. Of 26 adjacent index/time/subsecond pairs, selected counter changed in 3 (raw modulo deltas 1,1,12), context counter changed in 8 (2 six times, 3 once, 6 once). These are raw counter observations, NOT ground-truth steps or accuracy estimates. No R22, Type43, Type51 or Type52 acquired. Do not sum unique observations across separate logs.

## Implementation/validation

Separate Swift/Python finite-state predictor and 51-slot assembly references; no production caller, no firmware weights, no sensor calibration or guessed gait labels. Four Python unittest cases and isolated Swift compile/assertion harness passed locally, including exact one-gradient fixture, perfect prediction, bounded five-iteration residual reduction, input protection and feature ordering. Native XCTest source is added but not executed locally. No change to physiological algorithms, raw history, BLE settings or security gates. Remaining: prove raw-to-processed inputs and timing, obtain calibrated movement labels, locate gait producer and actual IPA sports classification; then validate before production promotion.
