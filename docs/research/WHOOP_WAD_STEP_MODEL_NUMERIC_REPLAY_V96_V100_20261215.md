# V96–V100 — actual motion step-selector parameter arrays and numerical replay

2026-12-15 IST. Rehashed local expanded Maverick 50.41.1.0 reference, 1,734,960 bytes, SHA256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80, and WHOOP 5.83.0 main executable SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e. Fresh LLVM Thumb disassembly and direct branch census on the actual reference firmware. New local numerical evaluation in Python/numpy using host libm fmaf and expf. No execution of vendor machine code, new IPA disassembly, live sensor operation, or vendor API requests. All instruction addresses are file offsets; static +0x49000 mapping is not a live address map. No signature or installed 50.44.1.0 equivalence established.

## V96 — parameter arrays identified by actual layer initialization

Prior FIRMWARE_STEP_SELECTOR_20261214.md established the architecture but did not evaluate weights. Actual 0x73950..0x73990 writes linked dense layer descriptors: word +0 weight pointer, +4 bias pointer, +8 packed u16 input/output counts, +0xc next layer. Literals at 0x73994..0x739c0 establish descriptor chain; subtract the previously corroborated static image mapping 0x49000 from each parameter pointer. The arrays are contiguous nonoverlapping little-endian binary32 spans:

| Layer | Input/output | Weight file offset / count | Bias file offset / count |
|---|---|---|---|
| 1 | 51 / 32 | 0x162090 / 1632 | 0x162010 / 32 |
| 2 | 32 / 32 | 0x163a90 / 1024 | 0x163a10 / 32 |
| 3 | 32 / 1 | 0x164a94 / 32 | 0x164a90 / 1 |

Total 2,688 weights and 65 biases = 2,753 floats, 11,012 bytes, all finite. No coefficient values or private firmware committed. 0x73876..0x7389e selects output row, calls 0x67ea8 for the dot product and adds the output bias. 0x67ea8 starts from zero and accumulates successive VFMA.F32 operations. 0x738b2 -> 0x73828 clamps negative nonfinal values to zero. 0x738d0 traverses linked layers and invokes final sigmoid 0x7384a. This is a scalar network, not a sport probability vector.

## V97 — actual numerical evaluation (synthetic vectors, not labeled workouts)

On the exact verified image, loaded the six spans above in memory. For each dense output, sequential host libm fmaf over float32 inputs/weights starting at zero, then float32 addition of bias, ReLU on first two layers, expf-based final sigmoid. Five deterministic 51-dimensional synthetic vectors:

| Fixture | Scalar sigmoid output |
|---|---:|
| all zeros | 0.2009594887 |
| all ones | 0.0000000021458744 |
| all 0.1 | 0.0278047603 |
| alternating +0.1 / -0.1 | 0.2540973723 |
| evenly spaced -0.25 to +0.25 | 0.1740402877 |

Independent float64 evaluation from float32 inputs and the same arrays matched the first/third/fourth fixture within 2e-9 absolute error (0.2009594873, 0.0278047588, 0.2540973704 respectively). This is a numerical implementation cross-check, not a bit-exact emulation of vendor expf/FPSCR or independent confirmation of active model use. All fixtures bypass native feature assembly, gating and smoothing. Do not interpret any fixture as a real workout, class or physical detection accuracy. No model file or coefficients exported. No production scorer integrated.

## V98 — new upstream descriptor linkage

Actual 0x73030 calls 0x67914, returning static object 0x100bb590; calls 0x6791c, which obtains pointer from slot 0x100bba4c and returns object byte +0x1c. At 0x73062 passes both to the 51-feature function 0x73608. 0x677b0 initializes the shared descriptor container: 0x677ca/0x677c8 load 0x100bb5cc/0x100bb590 from literals at 0x677fc/0x677f8, 0x677d0 invokes 0x67708, then 0x677de stores its original context to slot 0x100bba4c. Full aligned branch census finds 0x6364e -> 0x677b0 and 0x63c5a -> 0x67808. The latter loads context pointer 0x100ae91c, passes three 100-position axis spans +0xe18/+0xfa8/+0x1138 and input flag. 0x67808 processes each axis via 0x67e48 with count 100, updates an accumulated count, increments byte +0x1c at 0x6786a..0x67878 and resets it after the second call at 0x6787c. Conditional branch either calls three descriptor reset/adjust helpers or invokes 0x68208 then 0x67d30/0x684d2. 0x68208 iterates three axis descriptors at 20-byte stride and calls 0x68124 with 25 positions per axis. 0x67dcc initializes each descriptor with 15 coefficients, two pointers and a 0.1 float constant; exact adaptive convergence behavior remains separate. 0x67708 passes separate backing storage regions and initializes the same descriptor object used by the step selector. This strengthens the upstream feature ownership and identifies the passed phase flag as state derived from a shared two-call update counter, not a sport ID. No claim all 45 coefficient values can be reconstructed from R18 alone.

## V99 — selector versus workout decision

Reproduced direct BL 0x58ab6 -> 0x73030 and 0x73062 -> 0x73608. Feature slots 0..44 copy three 15-position coefficient groups; 45..47 are held/accumulated sums of squares of motion axes, 48..50 copy three descriptor values. Separate adjacent-difference energy accumulators are held/reset according to the phase bit. 0x737bc loads epsilon 1.000000013351432e-10; 0x737c4 calls math helper 0xac018 and 0x737cc multiplies by 10, comparing to -20 at 0x737d4. Low gate path sets raw score zero. 0x737e2 invokes actual model on qualified input; 0x737e6..0x73806 smooths output with alpha 0.7. At 0x736fa compares threshold 0.24 to score, first branch on threshold < score, else second branch, then accumulates chosen u16 increment modulo 65536 at 0x73708..0x7370a. No automatic workout onset/termination or sport class output on this path. Prior R18 source-selector/override mapping remains applicable.

## V100 — evidence boundary

New positive result: actual weights/bias spans and numerical step-selector forward evaluation verified locally, plus shared descriptor initialization and update-phase provenance. This is not the missing original 45-sport classifier. No fresh qualified R24/R28 serializer, original workout boundary algorithm, confidence ranking, actual device cadence readback, real labeled motion replay or native CI. No private firmware, weights, production scoring, BLE, history, HRV, sleep, recovery, strain, calorie or activity algorithm changes. Documentation only; keep PR #640 draft. Avoid claiming parity or presenting synthetic model scores as accuracy.
