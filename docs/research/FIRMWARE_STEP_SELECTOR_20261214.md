# Firmware step-model selector and R18 provenance — 2026-12-14

Pinned expanded firmware 50.41.1.0 SHA-256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. All instruction addresses are file offsets. Runtime mapping, manufacturer authenticity, installation authorization and equivalence to physical 50.44.1.0 remain unverified.

## Evidence

0x73030 passes three 100-position processed float arrays (input +0xe18, +0xfa8, +0x1138) to 0x73608. These arrays are NOT yet established as the raw R21 axes. 0x73624..0x73650 copies three groups of 15 descriptor words; 0x73714..0x73740 accumulates three axis sums of squares into feature slots 45..47; 0x736a8..0x736b6 copies three more descriptor words into slots 48..50. The separate three adjacent-difference energy accumulators feed a pre-inference gate at 0x737a6..0x737dc; their reset/hold behavior depends on the input bit 0.

Layer descriptors initialized at 0x73950..0x73990 and literals 0x739a4 (51/32), 0x73968 (32/32), 0x739c0 (32/1) establish 51 -> 32 -> 32 -> 1. 0x73862 performs dense dot products plus bias (0x67ea8); 0x738b2/0x73828 apply ReLU to non-final layers; 0x7384a applies sigmoid to the final score. 0x738d0 walks the linked layer descriptors. Weights and runtime inputs have not been reconstructed or validated.

0x735c4..0x73604 initializes selection threshold 0x3e75c28f (float32 0.24) and smoothing alpha 0x3f333333 (float32 0.7). 0x737e6..0x73806 updates score with (1-alpha)*raw + alpha*previous using FMA for the second term. The alternate hold path uses cached score without that update. 0x736c8 and 0x736dc invoke two independent stateful counter instances through 0x7347c and 0x73204; the latter computes vector magnitude, filtered extrema and transition qualification. 0x736ee..0x7370a chooses the first branch only when score > threshold and adds its increment modulo 65536. Exact behavior at NaN, signal-state transitions and branch-specific physical accuracy are outside this bounded finite-score reference.

0x73066 returns the counter to the caller's output word. 0x58ab6..0x58abe moves it to signal output +0x456 under flag +0x454. The full-frame writer 0x4f294 has an eight-byte envelope, hence the following inner offsets:
- inner 49..50: selected u16; model output when override active, otherwise context +0x1a12 (0x4f34c..0x4f358, 0x4f48a).
- inner 51..52: zero-extended context +0x1a14 byte (0x4f35c..0x4f360).
- inner 53..54: context +0x1a12 when override active, otherwise zeros (0x4f354..0x4f358, 0x4f492..0x4f496).
- inner 55: context +0x1a15 when 0..2, otherwise 255 (0x4f36e..0x4f378, 0x4f4fa..0x4f500).
- inner 56: 0 or 0x10 selected by override branch (0x4f364..0x4f36a, 0x4f49c).

These are writer facts, not proof of physical counter accuracy, class names, fresh sensor observations, or full sport classification. The upstream writer of +0x1a12..0x1a16, exact descriptor features, model weights and sport mapping remain unresolved.

## Bounded physical wire replay

Independent Gen5 envelope reassembly from original notification chunks, header CRC16 and payload CRC32 checked; command/event/data routes only. Two existing 50.44.1.0 logs: 78015 and 92187 bytes, 107 and 133 valid frames, 30 and 46 distinct R18 records per log, no CRC errors, skipped bytes, malformed JSON lines, residual bytes or conflicting duplicates within either log. All 76 per-log observations had override 16, gait 0, cadence high byte 0. 74 adjacent index/time/subsecond pairs had zero deltas in both counters. No source transition or labeled walking/running motion occurred. Observations are not a cross-log unique census or accuracy benchmark.

## Implementation

Add separate finite-score selector reference in Swift/Python and R18 writer-route view; surface the latter in native sensor diagnostics, leaving existing step counting and activity thresholds unchanged. Retained typed V18 rows omit high cadence byte; reference must report full layout match as unknown rather than assume zero. Optional snapshot metadata preserves legacy Codable decoding. Preserve contradictory raw observations; no new frame rejection, BLE settings, firmware changes, or physiological algorithms.

Validation: four Python unittest cases executed successfully in isolated package; actual reference Swift file compiled with minimal V18 stub and assertion harness (including Codable round trip). The full iOS target and new native XCTest cases remain pending CI. The implementation does not run the network, claim recovered weights, or infer a sport label.
