# V91–V95 — hardware gait configuration, initialization and decimation boundary

2026-12-15 IST. Actual read-only static analysis of the expanded Maverick 50.41.1.0 reference (1,734,960 bytes, SHA256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80), independently rehashed in local container. Main IPA executable SHA256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e also matched. New bounded Thumb LLVM disassembly and full-image aligned direct B.W/BL encoding census for the identified targets, with instruction windows verifying selected hits. No new IPA disassembly. Addresses below are file offsets unless indicated otherwise. Static RAM literals are not a live memory map. No manufacturer signature validation, installed 50.44.1.0 equivalence, sensor register operation, vendor API call, or execution of firmware.

Independent manufacturer cross-check at exact commit 9abfe2e112f0d219c293e8960e76ece882bbaebf:
- https://github.com/tdk-invn-oss/motion.arduino.ICM45686/blob/9abfe2e112f0d219c293e8960e76ece882bbaebf/src/imu/inv_imu_edmp_memmap.h
- https://github.com/tdk-invn-oss/motion.arduino.ICM45686/blob/9abfe2e112f0d219c293e8960e76ece882bbaebf/src/imu/inv_imu_edmp.c
- https://github.com/tdk-invn-oss/motion.arduino.ICM45686/blob/9abfe2e112f0d219c293e8960e76ece882bbaebf/src/imu/inv_imu_edmp.h
- https://github.com/tdk-invn-oss/motion.arduino.ICM45686/blob/9abfe2e112f0d219c293e8960e76ece882bbaebf/src/ICM45686.cpp
- https://github.com/tdk-invn-oss/motion.arduino.ICM45686/blob/9abfe2e112f0d219c293e8960e76ece882bbaebf/src/imu/inv_imu_edmp_defs.h

## V91 — native pedometer parameters

Seven independent addresses, byte widths, little-endian assembly and matching validation ranges. Reader helper 0x1c30c tail branches to indirect read 0x1c1ee; write helper 0x1c308 tail branches to 0x1c222. Raw register meanings and Q25 units are corroborated by the public manufacturer memory map; not a reconstructed ROM classifier or physical calibration.

| Parameter | SRAM offset / width | Firmware reader | Firmware writer | Validator | Inclusive accepted raw values |
| --- | --- | --- | --- | --- | --- |
| Step amplitude sensitivity | 0x3f0 / 4 | 0x796ba | 0x79728 | 0x1d4bc | 1006632..3019898 |
| Steps before count | 0x3dc / 2 | 0x79764 | 0x797a0 | 0x1d554 | 0..15 |
| Steps before event | 0x3de / 2 | 0x797c0 | 0x797fc | 0x1d5d4 | 0..7 |
| Step buffer timer | 0x3e2 / 2 | 0x7981c | 0x79858 | 0x1d654 | 0..225 |
| High vibration threshold | 0x3f8 / 4 | 0x79878 | 0x798e6 | 0x1d6d4 | 2949120..5210112 |
| Sensitivity mode | 0x3ec / 1 | 0x79922 | 0x7992c | 0x1d760 | 0..1 |
| Low/slow-walk amplitude | 0x3e8 / 4 | 0x79936 | 0x799ea | 0x1d7e0 | 1006632..3523215 |

Exact validation evidence: 0x1d4c0 subtracts 0xf5000 and 0x1d4c4 subtracts 0xc28; unsigned comparison against literal 0x1d52c = 0x1eb852 gives the listed inclusive interval. 0x1d556/0x1d5d6/0x1d656/0x1d762 compare to 15/7/225/1 with unsigned BHI reject. 0x1d6d6 subtracts 0x2d0000 and compares to 0x228000. 0x1d7e4/e8 subtracts the same lower bound as amplitude, then compares to literal 0x1d844 = 0x266667. These ranges match all seven public definitions exactly. Failed validators return 4. Success writes a field in static object 0x10072770 and tail branches to 0x1cdc4. No request to change any parameter. Q25 conversions are approximately 0.03..0.09, 0.087890625..0.1552734375, and 0.03..0.105 g. Public defaults are not asserted to be WHOOP's active settings.

## V92–V93 — boot capture and refresh

0x799a4 is the aggregate seven-field reader, stops on nonzero error; offsets in its input/output structure are +0, +4, +6, +8, +0xc, +0x10, +0x14. 0x79a26 writes exactly the corresponding fields in the same order. 0x1cd94 calls 0x795c2 then tail-calls 0x799a4 with object+8; 0x1cdac calls 0x7965c then tail-calls 0x79a26 with object+8. This makes the seven parameter slots in the larger object +8, +0xc, +0xe, +0x10, +0x14, +0x18, +0x1c.

The same pointer 0x10072770 is independently confirmed from literal words at 0x1d218, 0x1ce58, 0x1d494 and all seven validator pools. At 0x1cf7e initialization calls 0x79584, checks success, then 0x1cf8a reads parameters through 0x1cd94 and 0x1cf94 calls 0x1cdc4. The first function's own 0x795b2 calls 0x79392, which zeroes sensor SRAM 0..0x4bf sequentially, exiting early on error, and 0x795b8 calls 0x79454. 0x4c0 (1216 bytes) matches the TDK driver's EDMP_ROM_DATA_SIZE. Thus the read takes place *after* initial EDMP initialization, not a guarantee of preservation of settings across power loss. The 0x1cdc4 configuration path sets baseline row, disables eDMP through 0x79b80 at 0x1ce02, calls 0x79454 at 0x1ce08, restores saved parameters via 0x1cdac at 0x1ce10, then reenables through 0x79b54 at 0x1ce4a. The V70 dynamic-rate path independently does disable at 0x1d2bc, sets row at 0x1d2d0, initializes at 0x1d2dc, restores same pointer through 0x1d2ea, reenables at 0x1d2f6. No recalculation of these seven saved values shown in that path. The initial and dynamic-rate paths are distinct from a physical workout classification. The step buffer timer counts steps-related samples, not general activity end time.

## V94 — effective rate candidate (not a physical measurement)

0x79b80 clears bit 6 of register 0x2a; 0x79b54 sets it. The public driver names the matching EDMP_APEX_EN1 bit edmp_enable. The actual 0x79454 function saves registers 0x29/0x2a, masks interrupt sources (0x794b8..0x794e4), initiates reinitialization by writing 0 to 0x29 and 0x42 to 0x2a at 0x794f2..0x79502, sets on-demand bit 5 at 0x79514..0x79526, invokes wait helper with argument 200, polls at 0x79536, restores saved registers at 0x79548..0x7955c. Actual log string at literal 0x79578 identifies EDMP-not-disabled warning. This strongly matches manufacturer recompute_apex_decimation routine, without asserting identical binary/library versions or timing units.

TDK's check_dmp_odr_decimation reads SRAM 0x460 and checks selectors 1 and 7 for APEX input 100/400 Hz respectively (and 3/15 at 200/800 Hz, 0 at 25/50 Hz). This table is compatible with decimation by selector+1, yielding nominal 50 Hz for 100 and 400 Hz. Manufacturer reference getPedometer uses 200/raw steps per second at its standard configuration; inv_imu_edmp.h documents cadence register as u6.2 period in samples. Together with verified V70 APEX modes and the matching reinitialization sequence, this is a materially stronger 50 Hz internal-cadence-clock candidate, not proof of the actual sensor ROM's clock for either installed WHOOP mode. A raw aligned MOVW search found no 0x460 immediate candidate in the reference; that is not exhaustive across other encodings or indirect reads. No live readback of 0x460 or matched cadence ground truth; do not enable a production SPM conversion. For comparison only, at nominal 50 Hz the reference equation is 12000/raw SPM for nonzero raw period.

## V95 — remaining classifier gate

The known hardware gait vocabulary remains unknown/walk/run, not a sport-ID vocabulary. This batch verifies local firmware configuration and timing-related evidence, not original 45-sport inference, exact workout boundaries, or R24/R28 serializer. No fresh qualified R24/R28 producer found or claimed; not an exhaustive new writer scan. Distinguish ROM algorithm, firmware wrapper, sensor transport, server result delivery and independent STRAP classifier. No private firmware/IPA committed, device changes, physiological scoring, BLE, archive or classifier changes. No native tests run. Documentation only; PR #640 remains draft. Next discriminating evidence is an identifiable distinct multi-sport producer or qualified labeled sensor/result observations, not treating a step timer as the workout engine.
