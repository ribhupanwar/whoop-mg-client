# V30 — named WHOOP fusion modes and independent physical fused-row replay

## New static executable evidence

The STRAP-PC bridge was ready and reused the read-only WHOOP 5.83.0 build 805928 Ghidra project (job 95754227e5b446b58961e3202f3594c1). Re-read the V27 owner-run metadata report. The two direct live decompilations below extend the V28/V29 evidence.

- 0x106a93864, complete: the raw-frame path extracts both three-axis vectors from RawMotionFrame, calls 0x106aa0694 separately for each vector family, extracts timestamps and passes the transformed arrays to 0x106a93d64. The mode-dependent source-key construction contains Swift short-string literals 0x796e6f68616d ("mahony") when the low mode byte equals 1, otherwise 0x6b6369776764616d ("madgwick"). This corroborates the two update paths in V28/V29; it does not identify which is selected by the actual MG session.
- 0x106aa0694, complete: maps each output vector component from one of three source axes and applies a per-component Float32 multiplier. Actual MG and wrist-placement axis indices and multipliers remain unresolved; do not infer them from the operator alone.
- 0x106a94c40 and 0x106a93d64, complete: source-key changes reinitialize fusion state and reset resampler/timestamp state before fusion. Observed literal writes do not establish the complete gain configuration or device-specific initialization.
- Rechecked V24 output helper xrefs. The two rep-output helpers remain directly called by 0x106ac1f2c, but final repetition aggregation was not recovered in this turn. Later Ghidra reads intermittently errored, including the configuration helper query at 0x106a50e60. No absence inference.

## Independent reference

Added tools/research/motion_fusion_reference_v30.py and its tests. Uses standard quaternion kinematics and Madgwick-style normalized-gradient and Mahony-style PI gravity correction. The implementation uses an independent split-step prediction/correction update, explicit gains, proper signed axis permutation, first-sample shortest-rotation initialization, 0.8..1.2 g correction gate and bounded integral state. No absolute yaw calibration. These choices are not recovered original runtime parameters. The identity permutation used for the private replay is not a claim of the WHOOP placement map. No vendor implementation or weights copied. The reference uses the existing V29 filter and V28 row-packing code. Both dependencies were checked against their pinned Git hashes.

Eight local unittest methods passed: six stationary poses across both modes, ideal 90-degree rotation tracking, correction of a perturbed gravity orientation, valid axis transform and reflection/duplicate-axis rejection, reset after discontinuity, acceleration correction gate, strict block continuity/rail handling, and invalid inputs. The initial combined update failed the rotation test; corrected the time alignment by predicting to the current acquisition timestamp before correcting against its measured acceleration. Original test tolerance retained. Tested source hashes a5204913f09dd905b8de58c31b8b5525d77ab761 and 088e6f39d4e079df7c97e95112fde2f4da16c0d4.

## Physical replay

Local isolated copy of the existing strict V20 reassembly routines (not the whole repository CLI) matched inbound chunks to framed logs and verified both header CRC16 and payload CRC32 on 137 frames across the same three private captures. Two captures have zero live R21. Successful wrist capture has 31 R21 blocks, of which 29 qualify as one contiguous full-rate reference-profile segment. Excluded two incomplete/rail startup blocks. Replayed 2900 vectors per mode, nominal 100 Hz. Reference settings: axes (1,2,3), beta 0.05; or kp 1.0, ki 0.05. No physical orientation ground truth. Sample corrections were eligible at 2892 positions per mode, not proof of accelerometer validity during motion.

| Metric | Madgwick-style | Mahony-style |
|---|---:|---:|
| Input vectors | 2900 | 2900 |
| Output positions at 50 Hz | 1450 | 1450 |
| 9-channel feature rows | 1450 | 1450 |
| 11-channel feature rows | 1450 | 1450 |
| Finite scalar features | 29000 | 29000 |
| Disjoint complete 100-row windows | 14 | 14 |
| Disjoint complete 300-row windows | 4 | 4 |
| Max quaternion norm error | 2.22e-16 | 2.22e-16 |

This is one unlabeled motion capture replayed twice, not two independent validation sessions. Normalization error is a numerical invariant, not orientation accuracy. Window counts describe nominal tensor sizes only. Original model window hops, units, preprocessing equivalence and prediction accuracy remain unresolved. No runtime vendor model invocation, exercise labels, rep count or sports classifier result. No raw captures, individual feature vectors, serials or absolute timestamps committed.

Reproduce from the repository root (CLI imports the existing strict capture reassembler; full CLI and native iOS integration not executed in this environment):

    python -m unittest tools.research.test_motion_fusion_reference_v30
    python -m tools.research.motion_fusion_reference_v30 PRIVATE.jsonl --mode madgwick --axes 1 2 3 --beta 0.05
    python -m tools.research.motion_fusion_reference_v30 PRIVATE.jsonl --mode mahony --axes 1 2 3 --kp 1 --ki 0.05

Remaining: recover actual placement transforms/mode selection, verify original preprocessing against independently labeled physical motion, trace repetition aggregation and separate general sport start/end/classification producer. No production caller, BLE command, physiology change, proprietary model import or workout persistence. Keep research draft.
