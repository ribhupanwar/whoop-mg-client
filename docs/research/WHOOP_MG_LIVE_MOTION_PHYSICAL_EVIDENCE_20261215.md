# WHOOP MG live motion: physical evidence and general-sport inference boundary

Date: 2026-12-15. Research only. Source: owner-authorized local MG capture `mg-activity-motion-20261215-153303.log`, read in six bounded windows from the PC bridge (82,482 bytes, 128 JSONL rows). Raw capture remains private; no raw samples or device identifiers are committed.

## Verified acquisition

- Device model MG, hardware WS50_r00, firmware 50.44.1.0; authenticated notifications and CLIENT_HELLO, START_RAW_DATA, TOGGLE_IMU_MODE ACKs successful.
- 72 data notification chunks; 14,928 data-channel wire bytes; 12 Type 0x2B revision 21 records of 1,232 inner bytes. Independent CRC32 replay matched 12/12 wire records and 12/12 logged inner records.
- Accelerometer and gyroscope ODR metadata each 100 Hz in all 12 records. First two records have 99 samples per channel; next ten have 100. Total 1,198 three-axis sample rows per channel; 12 consecutive record indexes and one-second band timestamps with invariant fractional part.
- First-block gyro lower rail occurs in four rows, all three axes (12 axis values). These are diagnostic quality candidates, not validated sentinel semantics. Exclude the first two incomplete blocks for rhythm analysis, leaving 1,000 complete sample rows per channel in ten contiguous seconds. Do not interpolate missing startup samples.
- Source layout matches existing Gen5IMUBuffer.swift: accel count at 16, gyro count at 622, accel axes 20/220/420, gyro axes 632/832/1032, signed little endian. Use existing conversion scales 1/4096 g and 2000/32768 degrees/s provisionally; physical calibration not established by this capture.

## Exploratory motion features on ten complete seconds

Using the acceleration Euclidean magnitude, subtract the window mean and normalize lagged dot product by total centered energy. Search lags 20..200 samples. Strongest local peaks: lag 63 (1.587 Hz, correlation 0.318), lag 125 (0.800 Hz, 0.224), lag 180 (0.556 Hz, 0.077). A Hann-windowed DFT on the same window (0.5..5.0 Hz bins at 0.1 Hz spacing) has its largest magnitude-channel power bin at 1.5 Hz (17.0% of searched-band power). Magnitude standard deviation 0.2189 g. Gyro Z has a 0.8 Hz peak (22.8% of searched-band power); gyro magnitude's highest correlation peak in the stated lag range is 4.167 Hz (0.187).

These are periodic-motion witnesses, not a walking classification or verified step cadence. No synchronized activity label, HR trace or official automatically assigned sport ID is present. Arm motion and other movements can produce similar frequencies. No new classifier threshold is authorized.

## Transport limitations and next evidence

The intended 60-second window ended after 22.558 seconds at host elapsed time; sensor span was approximately 11.99 seconds. Last two arrivals differ by 4.118 seconds although their band timestamps differ by one second. Do not use arrival times as sample times. Reason for disconnect remains unknown. Session exit code 0 does not demonstrate duration completion. No STOP_RAW_DATA or mode-off ACK in the log; restore normal owner-app connection before a new test.

Four event 124 records coincide with raw-stream initialization; no evidence that these encode general sport IDs. Zero historical revision 21 records and zero dedicated Type 51/52 frames in this window does not establish their absence from firmware. Raw motion acquisition is demonstrated, general sport inference is not.

Use existing ordinary-day activity evidence and independently labelled wrist datasets while the owner is in the office; no simulated cycling or invented movement labels. Later collect a real workout with synchronized raw acquisition and original WHOOP automatic label/boundaries. Compare band metadata and events against the firmware/IPA/Android producer investigation. No inference location established by this capture alone.

Production BLE, physiological algorithms and classifiers unchanged. Research aggregate only.
