# R22 batch evidence and PIP consecutive-call candidate

2026-12-14. Complete owner-local 33234-byte r22-batch-evidence.log produced by 65d9d131, read at 0, 16384 and 32768 with consistent length and complete byte coverage. Pinned expanded 50.41.1.0 image SHA-256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. This is an aggregate report from owner-local original image numerical candidate execution, not firmware execution or new physical band measurements.

## Actual owner-run results

Corrected scratch A/B each 384/384 bytes boot-zeroed; R22 ring 4900/4900 bytes. Literal pointer words located at 0x7d260/0x7d2ac. Load candidates 0x7d12e/0x7d170 are verified wrapper loads. Candidate 0x7ce9e is rejected: it is the second halfword of the 32-bit PUSH.W at 0x7ce9c, not an independent LDR. No additional absolute pointer matches in the reported census. This is not comprehensive RAM alias or write coverage.

| Target file offset | Direct branch encoding candidates | Adjacent ID 7 |
| --- | ---: | ---: |
| 0x68580 | 16 | 0 |
| 0x4edfc | 4 | 0 |
| 0x7aab0 | 5 | 0 |
| 0x7aafc | 14 | not applicable |
| 0x6870e | 2 | not applicable |

All counts untruncated. 16 initializer and four publication resolver calls match prior direct contexts (the nonadjacent ID 10 at 0x4cd54 is not detected by the adjacent immediate filter). Three additional descriptor-lookup candidates were verified as direct calls: 0x2d966 loads a dynamic index from context+0x30 and enumerates through <=22, 0x4424e loads a parsed stack value, 0x443e2 enumerates r5 from zero through 22 (loop exit 0x44556). The latter proceeds via descriptor visibility check at 0x444f4 before generic typed read at 0x4450a. A separate name-search routine 0x7aa78 traverses the 23-entry descriptor table with 40-byte stride and checks descriptor+0x25; 0x2ddc0 calls that lookup before generic read at 0x2de00. These generic accesses do not prove a dedicated v8 preparation or serializer consumer. 0x3f9f8 uses the separate eight-entry lookup 0x7aa5c (base 0x1affc0); 0x73c58 and 0x7a8c4 likewise use that table, not R22 descriptor ID 7. Fixed-pointer getters examined at 0x7ade0, 0x7ae20, 0x7ae64, 0x7aeb4, 0x7aef8 and 0x7af3c read addresses 0x1b0010, 0x1b0038, 0x1b0088, 0x1b0060, 0x1b03d0, 0x1b00d8 respectively; none points to R22 v8 descriptor 0x1b0218. No dedicated v8 consumer established; other computed/indirect paths or incomplete instruction-boundary coverage remain possible.

The owner report confirms six layers, 3168 signed 16-bit weights, 137 float32 biases, 6884 contiguous tensor bytes. All six synthetic numerical probes completed with locally retained original coefficients:

| Input | Zero-initialized MSE | Seeded scratch MSE |
| --- | ---: | ---: |
| zero | 0.10849470825449928 | 0.14202338482422935 |
| impulse | 0.13147174203612805 | 0.17028784885982173 |
| ramp | 0.12217014036020973 | 0.1598321256226226 |

Every seeded output digest differs from the corresponding zero-state digest. Synthetic inputs are not physiological waveforms and these mathematical errors do not prove the firmware assessment decision. No coefficients or waveform contents exported.

## New uninterrupted-call hypothesis

Direct reread of 0x7d128 wrapper: encoder calls populate A/B; 0x7d1aa transposes B into A; 0x7d1c8 writes dense-1 into B; 0x7d1e6 writes dense-2 into A; 0x7d1f2 transposes A into B; 0x7d218/220 writes and rectifies decoder-1 into A; 0x7d24c/25a writes and rectifies caller output. No explicit wrapper-wide scratch clear was observed. On a normal completed call, candidate A is the first decoder's 96 floats and candidate B is the transposed second dense layer's 96 floats. The previous candidate discarded these buffers; expose their state internally and compare four consecutive zero-input calls and four mixed-input calls under the explicitly hypothetical no-intervening-writes lifecycle. Report output and scratch digests and mathematical MSE only. Per-call zero-reset baseline retained. Boot zeroing does not prove this uninterrupted lifecycle, even for the first physical call; other writers and interrupts have not been excluded.

23 isolated CI-layout unittest methods passed locally: 19 existing configuration/startup/batch tests plus four new sequence tests, including independently known transpose/decoder buffer values, sparse synthetic prior-state influence, bounded digest-only output and malformed seed rejection. Exact source/test Git blobs a832efe859834908f5490fdcebdd61d532dd6945 and 1bdba3aebbef735278d529064f45237f4e38b3d3. The prior model module matches blob 4a3f34928cb7d374c62baae77ad9e6d3a31f8d14. Original image sequence replay pending owner-local execution. No whole-repo CI claim, runtime equivalence claim, live band settings, physiological changes, firmware installation, or production scoring gate.

Run the same batch on this updated checkout to include the eight consecutive-call probes. Actual physical firmware is 50.44.1.0; equivalence to the reference remains unresolved.
