# STRAP optional cycling context — offline prototype

A separate activity detector must already provide a candidate and a verified time window. This helper tests whether independent observations support a Cycling name. It never writes a workout or changes a user label. No GPS, BLE or HealthKit permission is added and there are no device or account calls.

- **Optional crank cadence:** Bluetooth SIG CSCS v1.0.1, section 3.1.1.3, https://files.bluetooth.com/download/cscs_v-1-0-1-pdf/#page=11. Crank revolution and tick counters wrap; tick resolution is 1,024 Hz. Wheel-only telemetry and repeat/coasting readings cannot vote. Reconnect, stale data and out-of-order data must not create fake RPM. Require multiple non-overlapping recent cadence intervals from the explicitly chosen device inside the detected workout window. Timing and plausibility guards are prototype policy, not calibrated field accuracy thresholds.
- **Optional Watch import:** a source-verified cycling workout, independently recorded and aligned to the candidate, can corroborate the label. Do not use a STRAP-generated HealthKit reimport as its own confirmation. Read-only prototype does not claim to obtain such evidence from the app yet.
- **GPS speed alone never names cycling:** do not mistake a vehicle or rolling bicycle for the wearer's active ride. Missing accessory evidence does not stop existing band-only detection.
- **Validation:** eight deterministic synthetic tests passed. This is not a sensor connection test, paired Watch validation, native integration, or improved field accuracy claim. Next, evaluate with labelled indoor/outdoor rides, walk and vehicle negatives, coasting, disconnects and mixed/overlapping workouts on the intended devices.

Run: `python -m unittest -v tests.test_research_cycling_context`.
