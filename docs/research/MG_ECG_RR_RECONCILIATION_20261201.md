# ECG / R-R research reconciliation — 2026-12-01

## Confirmed already implemented on main
- `ios/Strap/Band/StandardHeartRate.swift`: SIG 0x2A37 RR ticks are converted with `round(raw * 1000 / 1024)`.
- `ios/Strap/Protocol/V18Record.swift`: v18 RR words are read directly as milliseconds.
- `ios/StrapTests/CrossSourceRRUnitParityTests.swift`: Type40, v18 and 0x2A37 parity tests already exist.

**Do not apply an indiscriminate 2.3% scaling change.** The source discussion at https://github.com/ryanbr/noop/issues/1505 contains conflicting earlier interpretations; later hardware analysis argues that v18 words are milliseconds, and the standard 0x2A37 stream alone requires tick conversion. Any change needs firmware-tagged matched raw beat trains and an end-to-end regression.

## Research backlog, not production authorization
1. Audit exact 500-ms RR fill-value artifact and ectopic/NN selection. Do not blanket-reject physiological 500-ms beats; distinguish sustained exact-value runs and device diagnostics from legitimate 120-bpm rhythms. Source: https://github.com/ryanbr/noop/issues/1505
2. Audit per-night motion/gravity coverage when history is empty, and show **suspected** entitlement/data-access problems rather than claiming proof from zero records. Source for investigation: https://github.com/OpenStrap/edge/issues/673
3. Validate raw R16 archival-before-trim and unique (device, timestamp, sequence) identity. Source: https://github.com/ryanbr/noop/issues/2847
4. Investigate opt-in MG-only command 126/127 under explicit firmware allowlist, safe shutdown, device consent and hardware testing. Do not silently turn on experimental commands. Source: https://github.com/ryanbr/noop/issues/2847
5. Evaluate ECG terminal grace with the 128-session corpus, preserving the native HRV sentinel and keeping ECG HRV out of overnight Recovery. Source: https://github.com/ryanbr/noop/issues/891

## Safety and validation
- Do not commit unedited human ECG waveforms to a public repository without appropriate rights/consent.
- A BLE ACK is not proof of ECG sensor acquisition.
- No new hardware execution or iOS CI success is asserted by this document.
- Protected algorithms must remain unchanged pending separate reference-data parity evidence.
