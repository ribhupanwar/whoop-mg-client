# R21 independent dense motion qualification

2026-12-13. The pinned 50.41.1.0 expanded image has SHA-256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. Addresses below are file offsets, not a verified runtime map. Do not infer register enumerations or factory calibration from the serializer.

## Writer evidence

The R21 writer at 0x4f694 stores revision 21 and the following metadata (inner-relative offsets subtract the 8-byte Format-1 header from its destination offsets):

| Inner offset | Wire field | Pinned writer evidence |
| --- | --- | --- |
| 13 | Peripheral code | 4 at 0x4f6ea |
| 14..15 | Nominal accel ODR | 100 at 0x4f6ee..0x4f6f2 |
| 16..17 | Accel count | zero-extended byte from source+0x1555 at 0x4f6f4..0x4f6f8 |
| 18 | Accel range code | 3 at 0x4f6fa..0x4f6fc |
| 19 | Accel flags | source+0x1559 at 0x4f6fe..0x4f702 |
| 20/220/420 | Accel axis arrays | fixed 200-byte copies at 0x4f704..0x4f730 |
| 620..621 | Nominal gyro ODR | 100 at 0x4f734..0x4f738 |
| 622..623 | Gyro count | zero-extended byte from source+0x1556 at 0x4f73c..0x4f740 |
| 624 | Gyro range code | 5 at 0x4f744..0x4f746 |
| 625 | Gyro flags | source+0x17b3 at 0x4f74a..0x4f74e |
| 626..631 | Gyro bias metadata | six explicit zero byte writes at 0x4f756..0x4f76a |
| 632/832/1032 | Gyro axis arrays | fixed 200-byte copies at 0x4f76e..0x4f79a |

Independent count values explain why capacity slots beyond the declared count must not be consumed. The static bias stores prove only this writer path; they do not prove that the sensor has zero physical bias or that compensation is disabled.

## Physical replay

Read the complete 573199-byte retained firmware-imu-research.log in two contiguous byte sections (287401 and 285798 bytes, split at an empty data reassembly buffer). Parsed raw FD4B0005 notifications only, checked CRC16-Modbus header and CRC32 payload, excluded logged frame mirrors. 91 inbound complete R21 observations, all exact 1232-byte shapes, zero bad header/payload CRC, discarded data bytes or residual wire bytes. No within-section exact duplicate payloads; global uniqueness across sections not asserted. Counts: 89 100/100; one 99/99; one 100/0. All 91 metadata tuples were peripheral/accel ODR/range/flags/gyro ODR/range/flags = 4/100/3/0/100/5/2, and all gyro bias bytes zero. One gyro-rail observation in the partial-count record, no accel rails; no invalid Q15 subseconds. 90 qualify the existing full clean nominal-rate accel prerequisite; 89 also qualify independent full nominal-rate gyro. This capture identifies firmware 50.44.1.0, not pinned 50.41.1.0 runtime equivalence. Motion norm under existing nominal scale was about 0.944..1.068 g; this is not controlled gravity or rotation calibration.

## Consumer correction

NativeIMUClassifierEvidence previously required both 100-vector blocks and rejected gyro rails, but did not independently check acceleration rails or nominal accel timing. Dense diagnostic acceleration now requires the existing 100 Hz/count/Q15/rail qualification and independent acceleration features. Rotation additionally requires its own full-rate/count metadata and bounded rail-free axes; missing or invalid gyro does not erase qualified acceleration and never becomes measured zero rotation. Exact R18 index/subsecond/wear pairing, qualified-row conflict handling and the existing diagnostic five-minute angle formula remain unchanged. Health diagnostics show paired rotation coverage and describe angle stability rather than proof of inactivity. Partial blocks remain retained and available to existing qualified per-block motion consumers, not this dense report.

Four focused Linux XCTest methods passed using the modified gyro qualification and complete NativeIMUClassifierEvidence declarations with reduced surrounding app types, real decoder method bodies and synthetic wire records. Matched the tested method/classifier/test Git blob hashes before push. Existing native test fixtures now contain observed nominal metadata and the relaunch test covers ten missing-gyro seconds. Full app/native CI, physical range/bias/axis calibration and exhaustive retained-corpus validation remain required. No raw storage, sensor commands, firmware security or protected physiological formula changes.
