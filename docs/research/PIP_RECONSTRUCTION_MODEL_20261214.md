# PIP signal reconstruction model: geometry and tensor inventory

2026-12-14. Expanded 50.41.1.0 reference SHA-256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80 (inventory reverified). Code offsets are base-zero file offsets. Tensor addresses below use the previously retained static import base 0x49000, not verified physical runtime addresses. Ghidra decompilation and xrefs returned busy; direct Thumb disassembly was available.

## Reconstructed architecture

Call sequence in 0x7d128, using integer ABI registers and stack argument setup, plus the inner loop bounds:

| Call | Operation | Input -> output | Bias static address | Weight static address | Scale binary32 bits |
| --- | --- | --- | --- | --- | --- |
| 0x7d162 | strided convolution-like | 1x24 -> 8x12 | 0x1b19e4 | 0x1b1a04 | 0x3757fd10 |
| 0x7d196 | strided convolution-like | 8x12 -> 16x6 | 0x1b1a64 | 0x1b1aa4 | 0x3840f993 |
| 0x7d1c8 | dense | 96 -> 8 | 0x1b2728 | 0x1b2748 | 0x3819c5ed |
| 0x7d1e6 | dense | 8 -> 96 | 0x1b2d48 | 0x1b2ec8 | 0x3766ee2f |
| 0x7d218 | transpose-convolution-like | 16x6 -> 8x12 | 0x1b20a4 | 0x1b20c4 | 0x37a6d78a |
| 0x7d24c | transpose-convolution-like | 8x12 -> 1x24 | 0x1b26c4 | 0x1b26c8 | 0x373abb0b |

The first two convolution-like calls and last two transpose-convolution-like calls use six-position kernels and stride two. The helper 0x7ccfc transposes a bounded 96-value array before the first dense call and after the second. There is explicit rectification (0x7ce20, replace nonpositive values with zero) after both encoder convolutions and both decoder convolutions, not between the dense calls. The dot-product helper 0x7cd80 loads signed halfwords and uses binary32 fused multiply-add; 0x7ce4c combines the dot product with layer scale and float32 bias. The convolution helpers likewise apply scale and bias. 0x7cdb4 has parity-dependent stride/reversal behavior; exact padding and boundary arithmetic must be verified rather than equating these routines to a standard library model.

All six layer bias and weight pointers are in the literal pool 0x7d264..0x7d2ab; shape-derived tensor intervals are contiguous from static 0x1b19e4 through exclusive 0x1b34c8. Total 3168 signed int16 weights (6336 bytes), 137 float32 biases (548 bytes), 6884 bytes of tensor storage. This is an autoencoder-like reconstruction architecture, not evidence of a specific model training set or clinical calibration.

## The 24 versus 25 position distinction

0x69130 zeroes two 100-byte arrays, normalizes 25 integer input positions by a positive maximum if one exists, calls 0x7d128, then 0x7cd44 with length 25. The model consumes a 24-position input and writes a 24-position output; final activation at 0x7d25a is explicitly bounded to 24. Position 25 of its caller's output array therefore remains its precleared zero in this inspected path. The comparison is mathematically (sum squared differences for the first 24 plus square of normalized position 25)/25. This is not a bit-exact binary32 emulation. The subsequent integer-accumulator branch and accumulated-count path described in R22_R26_SHARED_RING_ASSESSMENT_20261214.md still prevent inference of the wire assessment code from the MSE alone. No captured R22/R26 waveform is proven to be the internal normalized input.

## Implementation and scope

Added a read-only local image inspector (python -m whoop.research_pip_model --image PATH_TO_EXPANDED_IMAGE). It rejects wrong size/hash, computes tensor geometry and per-layer digests without exporting coefficients, checks bounds/contiguity and finite biases, and provides a separate mathematical MSE helper with the last zero reconstruction slot. Actual tensor bytes are on the owner PC and have not been read into this execution environment; no real tensor digest, weight extraction, bit-exact inference or 50.44.1.0 equivalence claimed. Five Python unit tests were executed in an isolated local directory on synthetic data, with source/test Git blob hashes 4a3f34928cb7d374c62baae77ad9e6d3a31f8d14 and d33ecc80bf948d54266d134862b2d43b75588cb2. Native CI and physical evidence remain outstanding. Named policy writers and publication gate xrefs still busy. No band commands, new production gates, physiology algorithms, firmware security or raw data changes.

## Encoder output-pointer correction and independent regression (follow-up)

The candidate at 5719be9233fd7b5f0cd7ec50375de75abd2e16bb was re-read against the direct Thumb bytes. At 0x7cf00 the exclusive-end base is destination-4, 0x7cf02 sets r7=1, and 0x7cf0e forms the first write pointer destination+4*r7. 0x7cf14 advances r7 by the output width, 0x7cf18 computes the exclusive end, and 0x7cf4a writes with post-increment before 0x7cf7e/80 tests equality. Hence the two inspected encoder calls write per-channel positions 1..11 and 1..5, not 0..11 and 0..5. The first position of each channel is not written by that loop; the following 96-value rectification still covers it. The previous candidate modeled one extra dot at the right boundary and a resulting cross-channel/scratch alias; that extra iteration is not supported by this pointer trace. Corrected candidate dot counts are ten 6-tap plus one 4-tap for the first encoder, and four 6-tap plus one 4-tap for the second. For those specific loop schedules there is no input-channel crossing. This is instruction-derived, not executed firmware validation.

The literal scratch pointers, corrected by decoding the exact little-endian words at 0x7d260 and 0x7d2ac, are 0x10112434 and 0x101125b4 (384 bytes apart). The earlier 0x1110... transcription was incorrect. Both are fully covered by the shown boot zero loop; initial contents at subsequent model calls and their lifetime are still not established. The revised candidate preserves each first slot and compares zero-initialized against explicitly seeded synthetic scratch states. Those are mathematical test conditions, not measured RAM state. A synthetic sparse-weight regression demonstrates that an initial scratch value can change the final reconstructed vector. Corrected local model and inference tests: 12/12 passed, source/test blobs 3bf2ab8b32b0a9225158d59109d9e374c300d4c5 and 8853f86cf714b17035f5960485c625053695da26. No whole-repository or physical inference equivalence claimed.

Additional mapping evidence: reset vector 0x4a4d9 maps with static base 0x49000 to file 0x14d8, which contains stack initialization, FPU setup, data copy and zeroing; the two alternative reset offsets 0x4a4d8 and 0x4a6d8 are ordinary mid-function paths. This strengthens the static base inference, not a complete runtime address-map proof. Actual coefficient bytes are still on the owner PC; the bridge provides bounded disassembly and image verification, not raw model extraction or arbitrary inference execution. To test the pinned local expanded image, run from the checkout of this branch: python -m whoop.research_pip_inference --image PATH_TO_EXPANDED_IMAGE. It emits only tensor digests and synthetic probe summaries, never coefficient arrays. No physical data, firmware modifications, BLE writes or production scoring changes.
