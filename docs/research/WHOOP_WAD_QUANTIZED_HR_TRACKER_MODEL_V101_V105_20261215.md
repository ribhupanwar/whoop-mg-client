# V101–V105 — actual quantized model parameter recovery, scalar replay and tracker consumer

2026-12-15 IST. Actual local analysis of expanded Maverick reference image: 1,734,960 bytes, SHA256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. Main 5.83.0 executable independently rehashed c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e. New bounded LLVM Thumb disassembly, pointer resolution and Python/numpy arithmetic with host libm fmaf/expf. No new IPA disassembly, execution of vendor machine code, vendor network calls, live band connection or manufacturer signature validation. All instruction addresses below are file offsets. Installed 50.44.1.0 equivalence unqualified.

## V101 — close the missing initialized-data mapping

Reference vector reset pointer 0x4a4d9 maps to Thumb entry 0x14d8 under previously corroborated +0x49000 flash mapping. At 0x14f4..0x1504 reset loads source, destination and exclusive destination limit from literal words at 0x152c..0x1534 (0x1e7424, 0x10060000, 0x1006950c) then copies consecutive 32-bit words. Source file offset 0x19e424; copy length 0x950c = 38,156 bytes; source span ends exactly at 0x1a7930, end of verified file. Separate zero-init loop at 0x1506..0x1516 begins at 0x10069510. Therefore initialized RAM pointer p in this copied interval maps to file offset 0x19e424 + (p - 0x10060000). This is static reset-copy evidence, not a measured runtime RAM dump.

## V102 — recover exact four-layer parameter spans

0x68234..0x682ac initializes linked descriptors with weight pointer +0, per-output weight-scale pointer +4, bias pointer +8, output count byte +0xc, input count +0xd, output scale +0x10, output zero point +0x14, next pointer +0x18. The weight pointers lie in initialized RAM; the per-channel binary32 scales and biases use the mapped flash span. Resolve the literal words beginning at 0x682c4, 0x682d8, 0x682ec and 0x68300 with the respective address mapping.

| Layer | Input/output | Signed int8 weight file offset / count | Float32 scale file offset / count | Float32 bias file offset / count | Output zero point |
| --- | --- | --- | --- | --- | --- |
| 1 | 45/15 | 0x1a5f30 / 675 | 0x10b238 / 15 | 0x10b1a8 / 15 | 59 |
| 2 | 15/10 | 0x1a61d3 / 150 | 0x10b274 / 10 | 0x10b1e4 / 10 | 52 |
| 3 | 10/10 | 0x1a6269 / 100 | 0x10b29c / 10 | 0x10b20c / 10 | 63 |
| 4 | 10/1 | 0x1a62cd / 10 | 0x10b2c4 / 1 | 0x10b234 / 1 | 108 |

935 signed weights, 36 finite positive channel scale factors, 36 finite biases. Four activation scales are the float32 literals at 0x682d0/e4/f8/0x6830c (approximately 0.20747833, 1.01820600, 1.59527802, 0.66437060). Input quantization descriptor 0x10067b04 maps to 0x1a5f28, float scale approximately 0.027639281, signed zero point 59. No coefficient values or model assets exported or committed. The 45 inputs are the three groups of 15 adaptive motion coefficients already identified in V98, not 45 sport outputs.

Actual 0x68348..0x68398 divides each float input by input scale, calls round helper 0xabaf0 and integer conversion 0xf98, adds zero point and stores the low byte (not a proven input saturator). Only bounded, representable finite fixture inputs used. 0x68318 accumulates unsigned input bytes times signed weights; 0x68334 sums signed row weights; at 0x68400 subtracts inputZeroPoint*sum(weights) from dot product. 0x68414..0x68426 converts to float32, multiplies by input scale, FMA with weight scale and bias. 0x6842a..0x68436 applies ReLU if requested; 0x6843a..0x68494 divides by output scale, rounds, adds output zero point and clamps to unsigned byte 0..255. 0x68546..0x6857e traverses layers and disables ReLU for final layer. Rounding helper's normal finite branches add half-unit to sign/magnitude representation and clear fractional bits, consistent with nearest ties away from zero. Exceptional conversion/FPSCR behavior not reconstructed.

## V103 — actual local inference, final output clamp

0x682b8 stores 0x7167 in descriptor +0xc: lower byte 103, upper byte 113. 0x68504..0x68516 clamps final output byte to [103,113], 0x68518..0x6853e subtracts final zero point, multiplies by negative final activation scale, calls exponential helper and computes sigmoid. The scalar output therefore has eleven possible quantized logit coordinates, nominal sigmoid range about 0.034829..0.965171. This clamp is not a sports-class confidence threshold.

Reconstructed row arithmetic in Python/numpy, host fmaf for the verified FMA, float32 intermediate scaling, round-nearest-away and host expf. Each dot-minus-zero-point row cross-checked against centered-input integer dot. Results on seven synthetic 45-feature vectors (not real workouts, bypass native descriptor history and gating):

| Fixture | Raw final uint8 | Clamped byte | Sigmoid |
| --- | --- | --- | --- |
| all zero | 87 | 103 | 0.0348290652 |
| all one | 0 | 103 | 0.0348290652 |
| all 0.1 | 91 | 103 | 0.0348290652 |
| alternating +0.1/-0.1 | 88 | 103 | 0.0348290652 |
| evenly spaced -0.25 to +0.25 | 33 | 103 | 0.0348290652 |
| all -0.5 | 0 | 103 | 0.0348290652 |
| fourth numpy default_rng(101).uniform(-0.4,0.4,45) vector, zero-based index 3 | 104 | 104 | 0.0655293316 |

Independent float64 quantized-layer implementation matched all seven raw final bytes. Exhaustive arithmetic verification of all 256 possible final bytes gives eleven distinct clamped coordinates and monotonicity. Upper clamp was checked on artificial final bytes, not a demonstrated upper-clamping end-to-end feature fixture. No vendor binary execution, bit-exact libm equivalence, model accuracy, physical activation, or full native preprocessing parity asserted.

## V104 — separate linear model and actual HR tracker linkage

0x676f0 initializes descriptor with pointer from literal 0x67704 = 0x10067a4c, feature count 45, and bias at pointer+0xb4. Reset-copy mapping resolves 45 float32 weights at file offset 0x1a5e70 and one bias at 0x1a5f24, all finite. 0x67d30 starts from bias, sequential FMA at 0x67d6a and sigmoid at 0x67d46..0x67d56. Same seven synthetic vectors produce scalar outputs approximately 0.08247122, 0.00000286236, 0.03092740, 0.08459633, 0.02752007, 0.94092619, 0.09756386 respectively. The actual 0x678f6 call result is stored at 0x678fe and overwritten by the quantized model result at 0x6790a on this qualified path; do not combine the two as a multi-sport ensemble.

Aligned direct branch census for selected entries found 0x63c5a -> 0x67808, 0x677d6 -> 0x68234, 0x678cc -> 0x67d04, 0x678f6 -> 0x67d30, 0x67906 -> 0x684d2; continuous instruction reads verify those sites. At 0x678aa stores scalar in context+0x34; 0x678ae..0x678bc supplies [score,1-score] to state update. 0x678c0..0x678cc obtains state statistic and calls 0x67d04. This final helper writes transformed statistic at output+0x18 and (1-statistic)*context coefficient at output+0x1c. The output object in caller is exact literal 0x63e3c = 0x100ae80c, passed on stack at 0x63c4a; later same register r6 passes the object to 0x671c8 at 0x63cd0. Literal references at 0x63e5c/60 resolve text "SIGPROC_HR_TRACKER: pdaf_filter.variance is NaN" and "...variance is non-positive". The tracker calls 0x670e4 at 0x67214: reads output+0x18 as factor a, previous variance at +0x14 and additive term at +4, computes new variance = a*a*oldVariance + additiveTerm. The separate 0x67108 at 0x67232 reads factor +0x18, state +0x10 and additive +0x1c, computes new state = a*oldState + additive. 0x67236/3e stores these results at +0x14/+0x10 before subsequent measurement processing. This closes an actual model-to-HR-tracker state-prediction linkage, rather than merely observing model execution somewhere in the HR caller. Exact physical interpretation of scalar, complete tracker mathematics and clinical performance not established.

## V105 — disposition

New positive evidence is initialized-data provenance, parameter layout, numerical replay of quantized and linear scalar models, final-output clamp and concrete downstream HR state/variance update. Neither is a demonstrated original sport-ID classifier. The 51-input step selector is separate. No new qualified R24/R28 serializer, original 45-sport prediction model/weights, automatic start/end decision or live ground-truth performance. No firmware or proprietary weights, raw user data, production BLE, history, sleep, HRV, recovery, strain, calorie, step or activity algorithm changes. No native CI. Documentation only; keep #640 draft. Next evidence should target genuinely distinct model or labeled original outputs rather than relabeling the now qualified HR motion model.
