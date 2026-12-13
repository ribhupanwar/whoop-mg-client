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
