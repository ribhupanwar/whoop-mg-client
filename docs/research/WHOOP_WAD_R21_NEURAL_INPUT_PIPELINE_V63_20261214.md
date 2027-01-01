# V63 — raw R21 to shared firmware motion-model input pipeline

New evidence closes the previously unresolved static raw-to-processed memory-layout gap from FIRMWARE_MOTION_DESCRIPTOR_20261214.md, FIRMWARE_MOTION_PREDICTOR_20261214.md and FIRMWARE_STEP_SELECTOR_20261214.md. This does not recover the original general sport classifier or its decision timing.

Reference expanded Maverick 50.41.1.0, previously pinned SHA256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80; 1734960 bytes. Re-read complete retained rebased targeted report firmware-sensor-result-v3-20261213-204352-799462.log (166496 bytes, same hash, 2820 indexed functions). Fresh bounded Thumb reads of each instruction and relevant literal word below. File offsets are not runtime instruction addresses. The static RAM literal values describe the reference image; live mapping, executing 50.44.1.0 equivalence, acquisition timing and exact per-record ownership are not independently established.

## 1. Shared raw context schema

R21 wrapper 0x4fe9c calls common metadata builder 0x4fbfc, 0x4feb8 calls 0x4f694 and 0x4fecc computes payload checksum. At 0x4f6ca the serializer loads its fifth argument (context) into r6. Fresh direct writer evidence:
- 0x4f6f4 reads context+0x1555, zero-extends into full-frame+0x18, i.e. inner[16:18] declared accel sample count. Constants at full-frame+0x15/+0x16/+0x1a are 4/100/3, with raw flag at +0x1b.
- 0x4f704..0x4f710 copies 200 bytes context+0x155a to full-frame+0x1c (inner 20).
- 0x4f714..0x4f720 copies 200 bytes context+0x1622 to full-frame+0xe4 (inner 220).
- 0x4f724..0x4f730 copies 200 bytes context+0x16ea to full-frame+0x1ac (inner 420).
- 0x4f73c..0x4f740 separately supplies gyro declared count. Gyro fixed-size copies from context+0x17b4/+0x187c/+0x1944 at 0x4f776/0x4f786/0x4f79a. Do not confuse the gyro arrays with the three accelerometer model inputs.

Raw conversion routine within 0x58dd8 uses the SAME context-relative accel offsets and count: 0x591ee count +0x1555, 0x5921e/0x59226/0x5923a signed16 reads from +0x155a/+0x1622/+0x16ea. Literal bytes at 0x5941c = 00008039 (binary32 1/4096). 0x59294..0x592a0 executes 100 iterations and repeats the final available source index for positive declared counts below 100. These are model-input positions, not extra acquired samples. Same layout does not establish the same physical record/context instance at runtime; transformed context copies exist.

## 2. Exact shared RAM address connection

Fresh 0x591f2 instruction loads r8 from PC-relative literal 0x5944c (bytes a0c20910 -> 0x1009c2a0). At 0x5923e stores X and advances r8 by 4; 0x5924a stores Y at advanced r8+0x18c = X address+400; 0x59266 stores Z at advanced r8+0x31c = X+800. 0x59272..0x59278 stores norm at advanced r8+0x4ac = X+1200. 0x592a2 loads 0x59420 = e0c80910 -> 0x1009c8e0; four calls to 0x57fdc use this address minus 0x640/0x4b0/0x320/0x190, independently corroborating all four contiguous 100-float arrays.

| Role | RAM literal-derived address | Offset relative to shared model caller base |
| --- | --- | --- |
| shared caller base | 0x1009b488 | 0 |
| X float array | 0x1009c2a0 | 0xe18 |
| Y float array | 0x1009c430 | 0xfa8 |
| Z float array | 0x1009c5c0 | 0x1138 |
| magnitude float array | 0x1009c750 | 0x12c8 |

Step route: 0x58ab2 loads PC-relative word at 0x58d48 = 88b40910 -> 0x1009b488. At 0x58ab6 calls 0x73030 with that base. 0x73034 preserves it in r4, 0x73050..0x73062 computes base+0x1138, +0xfa8, +0xe18 and count 100 for 0x73608. Existing verified descriptor/51-input dense model selects one of two step-counter branches; output copied from 0x73066 to signal output+0x456 at 0x58abe; R18 selected-counter route documented previously.

HR-associated route: 0x5889c loads PC-relative word at 0x589fc = 88b40910 -> same 0x1009b488. At 0x5889e calls 0x60314; 0x60344 saves first argument in r5, 0x603e6 restores it to r0, 0x603f0 calls 0x636ec. At 0x63c4c..0x63c5a the preserved input base is used for +0x1138/+0xfa8/+0xe18 arrays feeding 0x67808. Fresh 0x67844..0x67862 confirms three calls with 100 float positions to 0x67e48; 0x67e62..0x67e9c confirms persistent sum/count and division by configured group size. Prior reference establishes group size 8, two blocks -> 25 averaged samples per axis, 15 adaptive coefficients per axis; 45-input quantized 45->15->10->10->1 model feeds HR-associated processing. 0x60456..0x6047a reads a separate primary HR output value and rounds it; do not claim the scalar network output itself equals heart rate. Existing 51-slot input includes 45 coefficients, 3 axis energies and 3 prediction residual energies.

The direct RAM-address equality now establishes the static input-buffer bridge missing from prior work. It does not prove absence of intervening buffer mutations, dynamic scheduling or exact simultaneous model state. 0x60314 calls other helpers before 0x636ec. Validate actual reaching definitions and acquisition context identity before bit-exact model replay. Do not infer model weights or class meaning from these inputs.

## 3. Timestamp contract, not workout boundaries

Common metadata builder 0x4fbfc stores revision at object+0x3c, index argument at +0x38, caller-supplied epoch/subsecond pair at +0x2c/+0x30. R21 0x4f6d2..0x4f6e2 writes index at full-frame+0xb, time word at +0xf and subsecond at +0x13, corresponding inner 3/7/11. Same metadata builder called in R18 0x4fc62 with revision 18 and R21 0x4fe9c with revision 21. The wire timestamp is a supplied acquisition/record time, not the vendor's automatic workout start/end decision. No claim of identical per-epoch alignment or recovered onset/end threshold.

## Verification and integration decision

21 independent arithmetic assertions in JS passed for RAM offsets, 400-byte stride, three exact R21 wire offsets, context offsets and PC-relative literal locations; fresh actual instruction/literal reads support those identities. These are static consistency checks, not physical model or native CI tests. Existing compare_verified_inner in whoop/accuracy/firmware_motion_reference.py already reads precisely inner 20/220/420, guards observed accel profile/count, rejects rails and repeats the last valid sample for reference positions. No duplicate implementation or production decoder change needed. Existing independent descriptor/predictor references and step-selector reference remain research/diagnostic only. No new actual archive replay, physical activity validation or recovered weights.

Parallel V62 resource census and alternate inference selector discovery are distinct new IPA leads; neither actual owner-local run was present at the time of this report. Do not repeat already exhausted catalog, string codec, generic archive or cloud-location research. The complete general-sport decision producer and exact workout boundary calculation remain the missing portion, not a recovered result. No proprietary binary/weights imported, no band connection, firmware modification, physiological change or production promotion. Keep #640 draft.
