# PIP reference inference candidate: boundary arithmetic

2026-12-14. Reference expanded firmware 50.41.1.0, SHA-256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80, inventory reverified. Addresses are base-zero file offsets unless identified as literal pointers. This is a static instruction-derived numerical candidate, not a bit-exact firmware emulation.

## Encoder

The 0x7ce9c prologue reserves 0x60 bytes including saved registers. Stack argument offsets 0x60/64/6c/70 identify input channels, kernel width, additional width and stride. The two 0x7d128 call sites pass stride 2 and kernel width 6. At 0x7cef0..0x7cef8 the initial bound is output_channels - 2*(6-input_width), decreasing by 4 per output at 0x7cf6e..0x7cf7a. At 0x7cf28..0x7cf68 input start is 2*t; when start+6 <= input_width the bound is output_channels; when bound equals input_width it is replaced by 4; dot count is the smaller of this bound and 6. No negative start occurs for these calls. The 0x7cf90..0x7cfc0 input channel and weight offsets and per-channel scaled dot accumulation are explicit. The original candidate's count lists included a spurious final iteration. The corrected destination pointer trace in PIP_RECONSTRUCTION_MODEL_20261214.md establishes writes to positions 1..11 and 1..5, preserving position 0 before rectification. The two corrected dot-count lists are [6,6,6,6,6,6,6,6,6,6,4] and [6,6,6,6,4]. Neither inspected loop crosses an input-channel boundary. The old adjacent-output scratch-read hypothesis is superseded; do not use it as evidence. Both scratch pointers are still 384 bytes apart, and the preserved first positions can depend on initial scratch state. The actual contents, lifetime, and initialization at model invocation remain unverified.

## Decoder

For the inspected even widths 6 and 12, the loop translation of 0x7cfd0 and odd/even helper 0x7cdb4 reduces to input position j and signed weight index k = t+2-2*j, retained if 0<=k<6 and 0<=j<input_width. Output width doubles. Weight order is input-channel major, then output channel, then six weights, from 0x7d006..0x7d00a, 0x7d0de..0x7d0f8 and channel stride update. Dense is output-major. Transposition at 0x7ccfc makes the bottleneck input time-major and restores channel-major decoder layout.

## Offline candidate

Run on the owner PC from a checkout containing this commit:
    
    python -m whoop.research_pip_inference --image PATH_TO_EXPANDED_IMAGE

The command requires exact pinned size and SHA-256, loads all six tensor pairs locally, evaluates zero, impulse and ramp synthetic vectors, and emits only layer metadata, digests, output digests and mathematical MSE. It does not export raw tensors, accept private waveform logs, install firmware or change the band. Numerical operations round to binary32 after double multiply-add; exact hardware fused rounding, floating-point control state and actual model coefficients/output validation are outstanding. The internal assessment routine's other branches are not inferred from the model output. The live bridge does not expose a supported raw-image download or arbitrary local execution endpoint; the actual coefficient run therefore remains pending on the owner PC.

Historical validation of the superseded candidate: five isolated Python unittest methods plus the previous five model tests ran successfully (10/10); one initial out-of-bounds destination test exposed an IndexError, corrected by an explicit output bound check before the successful rerun. Exact tested blob hashes: module 12ecc13915d157fe5b64c0f8094906793cf80fb3, tests fe80e1a5f3236ab0c1d68cb1803a6bb8946412f0. The historical scratch-adjacency test reproduced the obsolete extra iteration; it is not firmware validation. Commit aa506fdb corrected the pointer bound and added retained-slot/scratch-state regressions (see PIP_RECONSTRUCTION_MODEL_20261214.md). No native consumer, production scoring, calibration, history or firmware security changed. R22 publication gate remains unresolved.
