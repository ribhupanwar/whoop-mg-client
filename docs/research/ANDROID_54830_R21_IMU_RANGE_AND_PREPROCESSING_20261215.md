# Android 5.483.0 — named R21 motion fields, scale tables and paired-sample conversion

2026-12-15. Fresh offline inspection of actual owner-provided APKM (101826972 bytes, SHA256 7c2bc7d118d8735058344c6ef15958df833bb5d8fcfdd6139d00b948b6e311e0). Parsed all twelve base DEX class/method tables, followed code-item instruction boundaries and register arguments, and ran targeted direct-reference censuses. Offsets below are DEX-local. PC MCP tunnel did not respond; no new firmware decompilation or physical capture was performed. Firmware evidence is the existing #644 b6961bea61a78a69bdb7e20e32a315981533dc06 contract; STRAP decoder compared at #640 474b5f83a58ae37bced0e522102630485b31f2a8. No vendor execution, requests, model-weight access, private sensor data, production decoder changes or physiology changes.

## 1. R21 fields are independently corroborated by actual Android code

In classes.dex Lpv0/h$a;.a reads revision X and on value 21 constructs Lpv0/e at 0x2af0bc. Its classes5.dex constructor reads unsigned short fields at decoded offsets 14 (0x4a3550), 16 (0x4a3570), 622 (0x4a35b0), unsigned bytes at 18 (0x4a3590), 624 (0x4a35d0). It constructs six signed-short arrays via Ltz2/k;.b at offsets 20,220,420,632,832,1032, using the independent counts, and sets expected frame length 1244 at 0x4a3688. The helper classes11.dex 0xb7e54–0xb7e94 allocates count-sized arrays and reads ShortBuffer.get; on exception returns empty array. The default little-endian decoded ByteBuffer contract was separately established in the frame-time report.

Lhl0/b;.a (classes5.dex 0x362d90–0x362e0a) reads the getters and creates Lhl0/a via its range constructor at 0x362e04. Register mapping and the actual constructor field stores 0x363384–0x3633b8 connect the fields to ImuData.toString labels 0x3631d8–0x363278. This is independent evidence beyond inferred firmware offsets.

| Decoded inner offset | Named role | Type |
|---|---|---|
| 14 | samplingFrequency | uint16 |
| 16 | numberOfAccelReadings | uint16 |
| 18 | accelRange | uint8 |
| 20 / 220 / 420 | accelX/Y/Z | signed int16 arrays |
| 622 | numberOfGyroReadings | uint16 |
| 624 | gyroRange | uint8 |
| 632 / 832 / 1032 | gyroX/Y/Z | signed int16 arrays |

The mapper supplies dataCycleSequence via Lnv0/b;.T and explicitly sets subSequence=0 for this R21 view. The previously inferred gyro-side rate at offset 620, flags and padding are not separately named by this mapper. Do not assign their semantics beyond the existing firmware evidence.

## 2. Range-dependent physical scale recovered

Classes8.dex Lq52/f;.toString names StrapImuScale(accelFullScaleG, gyroFullScaleDps). Static initializer 0x43fb70–0x43fc2a constructs ordered double lists (0,2,4,8,16) and (0,125,250,500,1000,2000). Factory Lq52/f$a;.a 0x43f968–0x43f9be rejects zero codes and missing list elements, selects each table value by the respective index, and constructs the scale. Methods a(S)D and f(S)D multiply signed raw value by the selected full scale and divide by 32768.0, with exact constant at 0x43fa60 and 0x43fab0. Lq52/c;.a passes actual range getters h/n to the factory at 0x43f65a. Lq52/k;.a applies the two separate methods to three axes each at 0x440168/17c/190 and 0x4401ae/1c2/1d6.

For the pinned firmware R21 metadata codes 3 and 5, scales are exactly 8/32768 g per LSB and 2000/32768 dps per LSB. They match STRAP's existing V21_ACCEL_G_PER_LSB and V21_GYRO_DPS_PER_LSB at #640. This corroborates the nominal reference writer and app decoding; not a new physical calibration or a warrant to reinterpret alternate device ranges in production.

## 3. Live input and motion conversion boundary

Actual GATT callback Lbh2/b$f;.a (classes2.dex 0x23e4cc–0x23e520) checks revision 21 and packet type 0x2b, invokes wrapper factory, casts Lpv0/e, maps it through Lhl0/b;.a at 0x23e512, and emits to Lgm0/a$b;.d0 at 0x23e51a. The separate concrete service method Lcom/whoop/service/rearchitect/c;.d0 at 0x39f74c–0x39f75c reads its j1 flow and offers the supplied value. Exact direct reference census for Lhl0/b;.a found this one call. The inspected classes8.dex interface consumers Lq52/c, k and l read Ltv0/b$b; getters for time, range, independent counts and all six arrays. A complete runtime subscription link from service j1 to these consumers is not established here.

Lq52/l;.a requires positive equal counts, each of the six array lengths matching its declared count and matching caller-provided sampling frequency. Lq52/c;.a obtains the scale, checks that validator, constructs a pair (dataCycleSequence, subSequence) and compares it to the previously stored pair; repeats increment a counter rather than reaching the sample conversion. Other candidates reach Lq52/k;.a. Conversion computes the minimum over declared counts and actual six array lengths, derives a starting instant via Lq52/o;.a, and creates one time-stamped six-axis motion value per index. Lq52/o;.c converts the clock to Instant.ofEpochSecond(seconds, floor(ticks*1e9/32768)); methods a/b add integer nanosecond offsets for subsequence*maxCount/rate and sampleIndex/rate. The R21 mapper supplies subsequence zero. This establishes a local IMU preprocessing contract, not the original general sport inference model. Do not confuse local paired-sample gating with history capture, sensor upload or durable data retention.

## 4. Frame-validation scope correction

Lov0/b;.j (classes.dex 0x2ae9f0–0x2aeb50) checks frame validity, minimum length, alignment and payload availability, then reads trailer CRC and invokes Lvv0/c;.a over the payload-only buffer. Actual Java CRC32 constructor and value path at 0x2b1636–0x2b164e. Lim0/b;.h calls Lov0/b;.i and returns null on failure (0x299a70–0x299a94). The stricter Lpv0/h;.i0 size/CRC method has two direct invoke hits in the all-DEX selected instruction-aware census: classes2.dex 0x2291be (inside a realtime R10 wrapper branch) and classes9.dex 0x1c3124 (history tracking via Lpv0/h$a factory). That factory selects revisions 7,10,11,20,21, NOT 19 or 22. The research collector separately creates R19 and R22 wrappers at 0x435a18/2c and calls Lge2/a;.a, which simply appends to a list at 0x2282ee. No direct i0 call at that collector path; this does not exclude other validation or indirect calls.

The 184-byte R22 wrapper constant previously found must NOT be used as a Gen5 rejection gate. Existing #627/#644 evidence uses 176-byte inner R22; with the 8-byte header and 4-byte trailer the nominal full size would be 188. This differs by four bytes from the wrapper constant. R19 180 likewise is wrapper evidence only. Different variants or a stale constant remain possible; physical provenance is needed. Do not discard qualified captures based on this discrepancy.

## 5. Reproduction and safeguards

Actual local execution on the pinned APKM: 58/58 selected semantic references, constants and normalization checkpoints verified. Four synthetic unittest methods passed (nominal range and axis order, alternate range conversion, invalid-rate/count/range rejection, and unpaired startup handling). Run python tools/research/verify_android_54830_imu_contract.py <APKM> and python -m unittest discover -s tests -p test_android_54830_imu_contract.py. The strict research view accepts only qualified inner R21 lengths/routes, both counts equal and positive, nominal rate by default, and known nonzero range indices; it does not replace production decoding, CRC, or independent retention of accel-only/gyro-only packets. No synthetic fixture is represented as physical ground truth. Remaining: physical alternate-range calibration, genuine R19/R22 specimens, end-to-end subscription provenance, general sport producer and original server model. Keep #641 draft and no production activation.
